import Foundation
import Darwin

@main
struct HarnessServerTest {
    static let program = #"""
    #!/usr/bin/python3 -I
    import pathlib, json, time, os, sys
    base=pathlib.Path(__file__).parent
    assert sys.argv[1:]==['--profile','acp']
    assert os.environ['DSH_PERMISSION_MODE']=='read-only'
    assert not any(k in os.environ for k in ('SSH_AUTH_SOCK','OPENAI_API_KEY','DEEPSEEK_API_KEY','NODE_OPTIONS'))
    sessions={}; asks={}; n=0; call=2000
    def log(s):
        with (base/'events').open('a') as f:f.write(s+'\n')
    def send(**kw):print(json.dumps(dict(jsonrpc='2.0',**kw)),flush=True)
    def reply(obj):send(id=msg['id'],result=obj)
    def val(route):return json.dumps([route,"deepseek-v4-flash"],separators=(',',':'))
    def config(room):
        return [dict(id='model',currentValue=room['model'],options=[dict(group=route,options=[dict(value=val(route),name='deepseek-v4-flash')]) for route in ('deepseek-account','deepseek-official','external')]),
                dict(id='reasoning_effort',currentValue=room['reasoning_effort'],options=[dict(value=v,name=v) for v in ('off','low','high','max')])]
    def stream(kind,text):
        send(method='session/update',params=dict(sessionId=sid,update=dict(sessionUpdate=kind,content=dict(type='text',text=text))))
    def answer(sid,rid,text):
        send(method='session/update',params=dict(sessionId=sid,update=dict(sessionUpdate='agent_message_chunk',content=dict(type='text',text=text))))
        send(id=rid,result=dict(stopReason='end_turn'))
    for line in sys.stdin:
        msg=json.loads(line);assert msg['jsonrpc']=='2.0';m=msg.get('method');p=msg.get('params',{});sid=p.get('sessionId')
        if m is None:
            sid,rid=asks.pop(msg['id'])
            result=msg.get('result',{}).get('outcome',{})
            assert result.get('optionId')!='always'
            answer(sid,rid,'approved' if result.get('optionId')=='once' else 'denied')
            continue
        log(m)
        if m=='initialize':
            assert p['protocolVersion']==1 and not p['clientCapabilities']
            caps={} if (base/'noresume').exists() else dict(sessionCapabilities=dict(resume={}))
            reply(dict(protocolVersion=1,agentInfo=dict(name='deepseek-harness-acp',version='test'),agentCapabilities=caps))
        elif m=='session/new':
            path=pathlib.Path(p['cwd'])
            assert path.is_absolute() and path.is_dir() and not list(path.iterdir()) and p['mcpServers']==[]
            assert all(r['cwd']!=p['cwd'] for r in sessions.values())
            n+=1;sid='room-'+str(n)
            sessions[sid]=room=dict(model=val('deepseek-account'),reasoning_effort='high',cwd=p['cwd'])
            (base/sid).write_text(json.dumps(room))
            reply(dict(sessionId=sid,configOptions=config(room)))
        elif m=='session/resume':
            if not (base/sid).is_file():
                send(id=msg['id'],error=dict(code=-32602,message='SECRET-ERROR'));continue
            room=json.loads((base/sid).read_text())
            assert room['cwd']==p['cwd'] and sid not in sessions and p['mcpServers']==[]
            assert not list(pathlib.Path(p['cwd']).iterdir())
            sessions[sid]=room
            reply(dict(configOptions=config(room)))
        elif m=='session/close':
            sessions.pop(sid);reply({})
        elif m=='session/set_config_option':
            room=sessions[sid]
            if p['configId']=='model':
                assert p['value'] in (val('deepseek-official'), val('deepseek-account'))
                room['reasoning_effort']='high'
            room[p['configId']]=p['value'];(base/sid).write_text(json.dumps(room))
            reply(dict(configOptions=config(room)))
        elif m=='session/prompt':
            room=sessions[sid];q=p['prompt'][0]['text']
            log('query '+sid+' '+room['model']+' '+room['reasoning_effort'])
            stream('agent_thought_chunk','SECRET-THOUGHT')
            if q=='crash':os._exit(2)
            if q=='bad':
                send(id=msg['id'],error=dict(code=-1,message='SECRET-ERROR'));continue
            if q=='await-cancel':
                room['pending']=msg['id'];stream('agent_message_chunk','pending');continue
            if q=='ask':
                call+=1;asks[call]=(sid,msg['id'])
                send(id=call,method='session/request_permission',params=dict(sessionId=sid,toolCall=dict(title="echo fixture",kind="execute"),options=[dict(kind="allow_always",optionId="always"),dict(kind="allow_once",optionId="once")]))
                continue
            stream('agent_message_chunk','accepted:')
            if q=='stream':time.sleep(.2)
            answer(sid,msg['id'],sid+':'+room['reasoning_effort'])
        elif m=='session/cancel':
            rid=sessions[sid].pop('pending')
            send(id=rid,result=dict(stopReason='cancelled'))
    """#

    static func wait(_ message: String, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        guard condition() else { throw KitAIFailure("Test timed out / " + message) }
    }

    static func prepare(_ server: HarnessServer, _ chat: HarnessConversation) throws -> HarnessCatalog {
        var result: Result<HarnessCatalog, Error>?
        server.prepare(conversation: chat) { result = $0 }
        try wait("catalog") { result != nil }
        return try result!.get()
    }

    static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("Kite ACP " + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        let cli = base.appendingPathComponent("mock-dsh")
        let log = base.appendingPathComponent("events")
        try Data(program.utf8).write(to: cli)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        func count(_ event: String) -> Int {
            let contents = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            return contents.split(separator: "\n").filter { $0 == event }.count
        }
        let server = HarnessServer(executable: cli)
        defer { server.shutdown() }
        let first = HarnessConversation(), second = HarnessConversation()
        let account = "deepseek-account:deepseek-v4-flash", official = "deepseek-official:deepseek-v4-flash"
        var ready: Result<HarnessCatalog, Error>?
        server.prepare(conversation: first) { ready = $0 }
        let initial = try prepare(server, first)
        precondition(first.hasStarted && ready != nil && count("session/new") == 1)
        precondition(initial.models.map(\.id) == [account, official] && initial.selectedModel == account)
        precondition(initial.efforts == ["off", "low", "high", "max"] && initial.selectedEffort == "high")

        var partial = [String]()
        func send(_ text: String, _ room: HarnessConversation?, _ model: String? = nil,
                  _ effort: String? = nil) throws -> String {
            var result: Result<String, Error>?
            let job = server.send(prompt: text, model: model, effort: effort, conversation: room,
                                  progress: { partial.append($0) }, complete: { result = $0 })
            try wait(text) { result != nil }
            precondition(job.reportedModel == nil && !partial.contains(where: { $0.contains("SECRET") }))
            return try result!.get()
        }
        func expectError(_ text: String, _ room: HarnessConversation, _ model: String? = nil, _ effort: String? = nil) {
            do {
                _ = try send(text, room, model, effort)
                preconditionFailure("unexpected success")
            } catch {
                precondition(!error.localizedDescription.contains("SECRET") && !error.localizedDescription.contains("timed out"))
                if text == "bad" { precondition(error.localizedDescription.contains("登录")) }
            }
        }
        let answer = try send("stream", first, official, "max")
        precondition(partial.contains("accepted:") && answer == "accepted:room-1:max")
        let changed = try prepare(server, first)
        precondition(changed.selectedModel == official && changed.selectedEffort == "max")
        precondition(count("session/set_config_option") == 2 && count("session/new") == 1)
        expectError("external", first, "external:deepseek-v4-flash")
        expectError("unknown", first, official, "extreme")
        precondition(count("session/prompt") == 1)
        for _ in 0..<14 {
            let answer = try send("keep", first)
            precondition(answer == "accepted:room-1:max")
        }
        let other = try send("other", second)
        precondition(other == "accepted:room-2:high" && count("session/new") == 2)
        let denied = try send("ask", first)
        precondition(denied == "denied")
        var asked = 0
        server.permission = { key, title, reply in
            precondition(key == first.key)
            precondition(Thread.isMainThread && title.contains("echo fixture"))
            asked += 1
            reply(true)
            reply(false)
        }
        let granted = try send("ask", first)
        let probe = try send("ask", nil)
        precondition(granted == "approved" && probe == "denied" && asked == 1 && count("session/new") == 3)
        try wait("close probe") { count("session/close") == 1 }

        let job = server.send(prompt: "await-cancel", model: nil, effort: nil, conversation: first,
                              progress: { partial.append($0) }, complete: { _ in preconditionFailure("cancelled callback") })
        try wait("stream before cancel") { partial.last == "pending" }
        job.cancel()
        try wait("cancel") { count("session/cancel") == 1 }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        expectError("bad", first)
        let reused = try send("again", first)
        precondition(reused == "accepted:room-1:max" && count("session/new") == 3)
        server.discard(second)
        try wait("close second") { count("session/close") == 2 }
        expectError("closed", second)
        expectError("crash", first)
        expectError("lost", first)
        precondition(count("session/new") == 3)
        let replacement = HarnessConversation()
        let restarted = try send("fresh", replacement)
        precondition(restarted == "accepted:room-1:high" && count("initialize") == 2)
        server.discard(replacement)
        try wait("close last") { count("session/close") == 3 }
        RunLoop.main.run(until: Date().addingTimeInterval(2.3))
        let last = HarnessConversation()
        _ = try prepare(server, last)
        _ = try send("before restart", last, official, "max")
        let saved = last.persisted!
        precondition(count("initialize") == 3 && !saved.contains(cli.path) && !saved.contains("before restart"))
        server.discard(last)
        try wait("flush before restart") { count("session/close") == 4 }
        server.shutdown()
        let starts = count("session/new"), prompts = count("session/prompt")
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: base.appendingPathComponent("room-1"))) as! [String: String]
        let cwd = URL(fileURLWithPath: stored["cwd"]!)
        let empty = base.appendingPathComponent("empty")
        try fm.createDirectory(at: empty, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createSymbolicLink(at: cwd, withDestinationURL: empty)
        expectError("link", HarnessConversation(persisted: saved))
        try fm.removeItem(at: cwd)
        try fm.createDirectory(at: cwd, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let marker = cwd.appendingPathComponent("untouched")
        try Data().write(to: marker)
        expectError("nonempty", HarnessConversation(persisted: saved))
        precondition(fm.fileExists(atPath: marker.path))
        try fm.removeItem(at: marker)
        try fm.removeItem(at: cwd)
        let otherCLI = base.appendingPathComponent("another-dsh")
        try fm.copyItem(at: cli, to: otherCLI)
        let untrusted = HarnessServer(executable: otherCLI)
        do { _ = try prepare(untrusted, HarnessConversation(persisted: saved)); preconditionFailure("different dsh") }
        catch { precondition(count("session/resume") == 0) }
        untrusted.shutdown()
        let resumed = HarnessConversation(persisted: saved)
        precondition(resumed.hasStarted && count("session/resume") == 0)
        let resumedCatalog = try prepare(server, resumed)
        precondition(resumedCatalog.selectedModel == official && resumedCatalog.selectedEffort == "max")
        let after = try send("after restart", resumed)
        precondition(after == "accepted:room-1:max" && resumed.persisted == saved)
        expectError("duplicate", HarnessConversation(persisted: saved))
        expectError("corrupt", HarnessConversation(persisted: saved + "!"))
        precondition(count("session/resume") == 1 && count("session/prompt") == prompts + 1)
        server.shutdown()
        try fm.removeItem(at: base.appendingPathComponent("room-1"))
        let expired = HarnessConversation(persisted: saved)
        expectError("expired", expired)
        precondition(count("session/resume") == 2 && expired.persisted == saved)
        server.shutdown()
        try Data().write(to: base.appendingPathComponent("noresume"))
        expectError("unsupported", HarnessConversation(persisted: saved))
        precondition(count("session/resume") == 2 && count("session/new") == starts && count("session/prompt") == prompts + 1)
        print("Harness ACP lifecycle, restart/resume, route, effort, streaming, privacy, permissions and cancellation tests passed")

        #if SFTP_TEST
        if ProcessInfo.processInfo.environment["KITE_HARNESS_HANDSHAKE"] == "1", let executable = HarnessServer.locate() {
            // SFTP_TEST starts dsh with an empty HOME and DSH_HOME. Never send
            // an inference request or inspect credentials in this check.
            let installed = HarnessServer(executable: executable), session = HarnessConversation()
            defer { installed.shutdown() }
            let catalog = try prepare(installed, session)
            precondition(!catalog.models.isEmpty)
            installed.discard(session)
            print("Installed Harness ACP isolated handshake passed")
        }
        #endif
    }
}
