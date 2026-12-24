using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;

namespace CrossPet
{
    /// <summary>豆包客户端没有钩子，但它把每条消息的进度写进自己的运行日志（sdk_storage\log\saman_frontend_*.log）。
    /// 每次轮询读新增的几行，写成和其他接入一样的 doubao-state.json。只认事件名、会话编号和成败，不碰聊天内容。
    /// 日志是豆包内部的，不是公开接口：它改了事件名，这里就要跟着改。和 macOS 的 App+Doubao.swift 一样，改一边要改另一边</summary>
    sealed class DoubaoLog
    {
        static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"Doubao\User Data\sdk_storage\log");
        const string Mark = "\"eventName\":\"";
        readonly Dictionary<string, long> offsets = new Dictionary<string, long>();
        bool primed;
        // 正在回答的会话 → 它的几路记录。同一条消息，主窗口和启动器会各记一路，都结束了才算答完
        readonly Dictionary<string, HashSet<string>> live = new Dictionary<string, HashSet<string>>();

        public void Poll()
        {
            if (live.Count > 0 && Process.GetProcessesByName("Doubao").Length == 0)
            {
                foreach (var session in live.Keys) Write("sleeping", "SessionEnd", session);
                live.Clear();
            }
            if (Directory.Exists(Dir))
                foreach (var path in Directory.GetFiles(Dir, "saman_frontend_*.log").OrderBy(p => p, StringComparer.Ordinal)) Read(path);
            primed = true;
        }

        void Read(string path)
        {
            // 要打开了再看长度：豆包一直开着这个文件，目录里记的长度是旧的
            using (var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                // 桌宠启动前写下的不补演；之后新建的日志从头读
                if (!offsets.TryGetValue(path, out var from)) offsets[path] = from = primed ? 0 : file.Length;
                if (file.Length <= from) return;
                var data = new byte[file.Length - from];
                file.Position = from;
                var got = file.Read(data, 0, data.Length);
                var end = Array.LastIndexOf(data, (byte)10, got - 1);
                if (end < 0) return;   // 最后一行还没写完，下次再读
                offsets[path] = from + end + 1;
                foreach (var line in Encoding.UTF8.GetString(data, 0, end).Split('\n'))
                {
                    var at = line.IndexOf(Mark, StringComparison.Ordinal);
                    if (at >= 0) Handle(line.Substring(at + Mark.Length));
                }
            }
        }

        void Handle(string line)
        {
            string Field(string name)
            {
                var at = line.IndexOf("\"" + name + "\":", StringComparison.Ordinal);
                if (at < 0) return "";
                var rest = line.Substring(at + name.Length + 3).TrimStart('"');
                var stop = rest.IndexOfAny(new[] { '"', ',', '}' });
                return stop < 0 ? rest : rest.Substring(0, stop);
            }
            var name = line.Substring(0, Math.Max(0, line.IndexOf('"')));
            string session = Field("chat_session_id"), scene = Field("chat_session_scene");
            switch (name)
            {
                case "on_message_session_start":
                    if (!live.TryGetValue(session, out var streams))
                    {
                        live[session] = streams = new HashSet<string>();
                        Write("listening", "UserPromptSubmit", session);
                    }
                    streams.Add(scene);
                    break;
                case "on_message_receiving_start":
                    if (live.TryGetValue(session, out var one) && one.Count == 1) Write("writing", "PreToolUse", session);
                    break;
                case "deep_thinking_progress_show":
                    // 这条没有会话编号，算在正在回答的那个头上
                    if (live.Count > 0) Write("thinking", "PreInvocation", live.Keys.First());
                    break;
                case "on_message_session_end":
                    if (!live.TryGetValue(session, out var left) || !left.Remove(scene) || left.Count > 0) return;
                    live.Remove(session);
                    // 停下来的三种：答完、你点了停止（broken）、出错（数字错误码）
                    Write(Field("receive_success") == "1" ? "happy" : Field("receive_err") == "broken" ? "surprised" : "oops", "Stop", session);
                    break;
            }
        }

        /// <summary>和钩子一样写三份：按角色的、按客户端的（多桌宠时额外那只读它）、会话表（决定那只出不出来，TRAE 的会话也记在里面）</summary>
        static void Write(string pose, string ev, string session)
        {
            var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
            var state = new Dictionary<string, object>
            {
                ["pose"] = pose, ["event"] = ev, ["tool"] = "", ["ts"] = now, ["host"] = "doubao", ["session"] = session,
                ["turn"] = "", ["source"] = "doubao-log", ["originClient"] = "doubao", ["client"] = "doubao",
            };
            Store.WriteJson(Path.Combine(Store.State, "doubao-state.json"), state);
            Store.WriteJson(Path.Combine(Store.State, "doubao@doubao-state.json"), state);
            var table = Path.Combine(Store.State, "doubao-sessions.json");
            var sessions = (Store.ReadJson(table) ?? new Dictionary<string, object>())
                .Where(kv => kv.Value is Dictionary<string, object> e && e.TryGetValue("ts", out var ts) && now - Convert.ToDouble(ts) < 600)
                .ToDictionary(kv => kv.Key, kv => kv.Value);
            sessions.Remove(session);
            if (ev != "SessionEnd") sessions[session] = new Dictionary<string, object>
            {
                ["pose"] = pose, ["event"] = ev, ["ts"] = now, ["client"] = "doubao", ["source"] = "doubao-log", ["turn"] = "",
            };
            Store.WriteJson(table, sessions);
        }
    }
}
