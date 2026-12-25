import Foundation

/// Local JSONL peer. It has no dependency on a real Codex installation, account or network.
@main struct CodexServerTest {
    private static let program = #"""
        #!/usr/bin/python3 -I
        import json, os, pathlib, sys, time
        root = pathlib.Path(__file__).parent
        def log(line):
            with (root/'events').open('a', encoding='utf-8') as f:
                f.write(line + '\n')
        def send(**packet):
            print(json.dumps(packet, ensure_ascii=False), flush=True)
        def reply(**result):
            send(id=msg['id'], result=result)
        def notify(method, **params):
            send(method=method, params=params)
        def turn(key, status, items=None):
            return dict(id=key, items=items or [], status=status, error=None)
        def stream(tid, key, item, text):
            notify('item/agentMessage/delta', threadId=tid, turnId=key, itemId=item['id'], delta=text)
        def approval(name, number, expected, **fields):
            args = dict(threadId=tid,turnId=key,itemId='action-'+str(number),startedAtMs=3)
            args.update(fields)
            send(id=number,method='item/'+name+'/requestApproval',params=args)
            answer = json.loads(sys.stdin.buffer.readline())
            assert answer == dict(id=number,result=expected), answer
            log('decision '+str(number)+' '+str(expected.get('decision', 'turn')))
        assert 'app-server' in sys.argv
        log('launch')
        threads, counts, released = {}, {}, set()
        for raw in sys.stdin.buffer:
            msg = json.loads(raw)
            method = msg.get('method', '')
            p = msg.get('params') or {}
            log(method)
            if method == 'initialize':
                assert p['clientInfo']['version'] == '0.19.1'
                reply(userAgent='fixture/1.0.0', platformFamily='unix', platformOs='macos', codexHome=str(root))
            elif method == 'initialized':
                continue
            elif method == 'config/read':
                reply(config=dict(mcp_servers=dict(fixture=dict(enabled=True,command='private'))))
            elif method == 'account/read':
                email = 'other@example.invalid' if (root/'other-account').exists() else 'fixture@example.invalid'
                reply(account=dict(type='chatgpt', planType='pro', email=email),
                      requiresOpenaiAuth=True)
            elif method == 'model/list':
                opts = [dict(reasoningEffort=e, description=e) for e in ('low', 'high')]
                reply(data=[dict(id='test-model', model='test-model', displayName='Fixture Model',
                    description='offline fixture', hidden=False, isDefault=True, inputModalities=['text'],
                    supportedReasoningEfforts=opts, defaultReasoningEffort='low')], nextCursor=None)
            elif method == 'account/rateLimits/read':
                limits = dict(limitId='codex', limitName=None, planType='pro', credits=None,
                    primary=dict(usedPercent=17, windowDurationMins=300, resetsAt=2000000000),
                    secondary=dict(usedPercent=84, windowDurationMins=10080, resetsAt=2000000600))
                reply(rateLimits=limits, rateLimitsByLimitId={'codex':limits})
            elif method in ('thread/start','thread/resume'):
                assert p['model'] in ('test-model', 'test-alternate')
                assert p['model'] not in p['developerInstructions']
                assert 'history' not in p and 'path' not in p
                probe = p.get('ephemeral', False)
                if not probe: assert p['config']['mcp_servers'] == dict(fixture=dict(enabled=False))
                agent = p['sandbox'] == 'workspace-write'
                cfg = p['config']
                assert cfg['features']['shell_tool'] == agent and cfg['features']['request_permissions_tool'] == agent
                assert 'tools' not in cfg and cfg['features']['view_image'] == agent and cfg['features']['multi_agent'] is False
                assert cfg['web_search'] == ('live' if agent else 'disabled')
                cwd = p['cwd']
                env = []
                if agent:
                    assert not probe and p['approvalPolicy']=='on-request' and p['approvalsReviewer']=='user'
                    assert p['runtimeWorkspaceRoots']==[cwd] and pathlib.Path(cwd).parent.resolve()==root.resolve()
                    assert cfg['sandbox_workspace_write']==dict(network_access=True,exclude_slash_tmp=True,
                                                                exclude_tmpdir_env_var=True,writable_roots=[])
                    env = [dict(environmentId='local',cwd=cwd,runtimeWorkspaceRoots=[cwd])]
                    sandbox = dict(type='workspaceWrite',networkAccess=True,excludeSlashTmp=True,excludeTmpdirEnvVar=True,writableRoots=[])
                else:
                    assert p['sandbox']=='read-only' and p['approvalPolicy']=='never'
                    sandbox = dict(type='readOnly',networkAccess=False)
                if method=='thread/start':
                    assert p.get('allowProviderModelFallback') is False and p.get('environments') == env
                    assert isinstance(p.get('ephemeral'),bool) and not p.get('dynamicTools')
                    assert bool(p.get('isolatedDynamicTools')) == probe and bool(p.get('baseInstructions')) == probe
                    if probe: assert '调用任何工具' in p['developerInstructions']
                    tid = 'thread-%s-%s' % (os.getpid(), len(threads)+1)
                    if not probe: (root/tid).touch()
                else:
                    assert p.get('excludeTurns') is True and not {'ephemeral','dynamicTools','isolatedDynamicTools','environments'}.intersection(p)
                    tid = p['threadId']
                    if not (root/tid).exists():
                        send(id=msg['id'], error=dict(code=-32600, message='unknown thread'))
                        continue
                    if (root/'wrong-id').exists(): tid = 'unexpected-id'
                    released.discard(tid)
                threads[tid] = (agent, probe, cwd, env)
                if (root/'invalid-sandbox').exists(): sandbox['type']='dangerFullAccess'
                if (root/'wrong-workspace').exists(): sandbox['writableRoots']=['/']
                reply(thread=dict(id=tid, ephemeral=probe, turns=[], modelProvider='openai'),
                      model='actual-snapshot-01', modelProvider='openai', cwd=cwd, approvalPolicy=p['approvalPolicy'],
                      approvalsReviewer='user', sandbox=sandbox, runtimeWorkspaceRoots=[cwd],
                      isolatedDynamicTools=probe)
            elif method == 'turn/start':
                tid = p['threadId']
                assert tid in threads and tid not in released
                agent, probe, cwd, env = threads[tid]
                assert p.get('environments') == env
                if not probe:
                    assert p['cwd']==cwd
                    context = p['additionalContext']['republicide']
                    assert context['kind']=='application'
                    if agent:
                        assert p['approvalPolicy']=='on-request' and p['approvalsReviewer']=='user' and 'Agent' in context['value']
                        assert p['runtimeWorkspaceRoots']==[cwd]
                        assert p['sandboxPolicy']==dict(type='workspaceWrite',networkAccess=True,
                                  writableRoots=[cwd],excludeSlashTmp=True,excludeTmpdirEnvVar=True)
                    else:
                        assert p['approvalPolicy']=='never' and '调用任何工具' in context['value']
                        assert p['sandboxPolicy']==dict(type='readOnly',networkAccess=False)
                counts[tid] = counts.get(tid,0) + 1
                key = tid + '-turn-' + str(counts[tid])
                assert len(p['input']) == 2 and all(i['type']=='text' for i in p['input'])
                assert p['model'] in p['input'][0]['text'] and 'Codex' in p['input'][0]['text']
                question = p['input'][1]['text']
                if question.startswith('agent-'): assert agent
                if question.startswith('readonly-'): assert not agent
                if question == 'switch-model': assert p['model'] == 'test-alternate'
                if question == 'switch-back': assert p['model'] == 'test-model'
                assert p.get('effort') == ('high' if 'second' in question else 'low')
                log('input ' + question[:100])
                log('sent ' + tid + ' ' + str(counts[tid]) + ' ' + question[:100])
                if question == 'reject-native':
                    send(id=msg['id'], error=dict(code=-32600, message='expected rejection'))
                    continue
                reply(turn=turn(key,'inProgress'))
                if counts[tid] > 1:
                    previous = tid + '-turn-' + str(counts[tid]-1)
                    notify('turn/completed', threadId=tid, turn=turn(previous, 'failed'))
                notify('turn/started', threadId=tid, turn=turn(key,'inProgress'))
                if question=='agent-approval':
                    approval('commandExecution',900,dict(decision='accept'),command='echo test',cwd=cwd,reason='test reason',
                             environmentId='local',availableDecisions=['accept','decline'])
                    notify('item/started',threadId=tid,turnId=key,item=dict(id='action-file',type='fileChange',
                           changes=[dict(path='file.txt',kind=dict(type='update'),diff='++')]))
                    approval('fileChange','file',dict(decision='decline'),reason='update')
                    extra = dict(fileSystem=dict(write=['/tmp/fixture']))
                    approval('permissions',902,dict(permissions=extra,scope='turn'),permissions=extra,cwd=cwd)
                    approval('commandExecution',903,dict(decision='decline'),turnId='stale',command='stale')
                    approval('commandExecution',904,dict(decision='decline'),environmentId='remote',command='not local')
                    approval('commandExecution',905,dict(decision='decline'),command='unsupported',availableDecisions=['cancel'])
                    approval('permissions',906,dict(permissions={},scope='turn'),permissions=dict(network=dict(enabled=True)),cwd=cwd)
                    approval('commandExecution',907,dict(decision='decline'),networkApprovalContext=dict(host='localhost',protocol='https'))
                if question in ('readonly-no-approval','agent-no-handler','agent-cancel-approval'):
                    approval('commandExecution',908,dict(decision='decline'),command='blocked')
                    if question=='agent-cancel-approval':
                        item = dict(id='unfinished')
                        continue
                if p.get('effort') == 'high': notify('model/rerouted', threadId=tid, toModel='alternate-id')
                if question in ('crash','native-crash'):
                    os._exit(29)
                item = dict(type='agentMessage', id='answer-'+key, text='', phase='final_answer')
                notify('item/started', threadId=tid, turnId=key, startedAtMs=1, item=item)
                stream(tid, key, item, '首段')
                if question in ('cancel', 'cancel-native'):
                    continue
                if question == 'first':
                    # Only finish the response once the first chunk was observed in Swift.
                    deadline = time.monotonic() + 4
                    while not (root/'stream-seen').exists() and time.monotonic() < deadline:
                        time.sleep(0.01)
                    assert (root/'stream-seen').exists()
                stream(tid, key, item, '完成')
                item['text'] = 'x'*(96*1024) if question == 'long-answer' else '首段完成'
                notify('item/completed', threadId=tid, turnId=key, completedAtMs=2, item=item)
                usage = dict(inputTokens=20, outputTokens=5, totalTokens=25,
                             reasoningOutputTokens=0, cachedInputTokens=0)
                notify('thread/tokenUsage/updated', threadId=tid, turnId=key,
                       tokenUsage=dict(total=usage, last=usage, modelContextWindow=1000))
                notify('turn/completed', threadId=tid, turn=turn(key, 'completed', [item]))
            elif method == 'turn/interrupt':
                assert p['threadId'] == tid and p['turnId'] == key
                reply()
                stream(tid, key, item, 'late')
                notify('turn/completed', threadId=tid, turn=turn(key, 'interrupted'))
            elif method == 'thread/unsubscribe':
                assert p['threadId'] not in released
                released.add(p['threadId'])
                reply(status='unsubscribed')
            elif 'id' in msg:
                send(id=msg['id'], error=dict(code=-32601, message='Unknown fixture method'))
        """#

    static func main() throws {
        setbuf(stdout, nil)
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("RepublicIDE 模拟服务 " + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("codex")
        try Data(program.utf8).write(to: cli)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        func events(_ name: String) -> Int {
            let data = try? String(contentsOf: dir.appendingPathComponent("events"), encoding: .utf8)
            return data?.split(separator: "\n").filter { $0 == name }.count ?? 0
        }
        func wait(_ label: String, until ready: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(7)
            while !ready() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            if !ready() { throw KitAIFailure("Timed out waiting for " + label) }
        }

        let server = CodexServer(executable: cli)
        defer { server.shutdown() }
        var catalog: CodexCatalog?
        var observedTokens = false
        server.onCatalog = { snapshot in
            precondition(Thread.isMainThread)
            catalog = snapshot
            if snapshot.tokens == 25 { observedTokens = true }
        }
        server.refresh()
        try wait("models and usage") { catalog?.models.count == 1 && catalog?.limits.count == 2 }
        let model = catalog!.models[0]
        precondition(model.id == "test-model" && model.name == "Fixture Model")
        precondition(model.efforts == ["low", "high"])
        precondition(catalog!.plan.lowercased().contains("pro"))
        precondition(
            catalog!.limits.contains {
                $0.used == 17 && $0.minutes == 300 && $0.reset?.timeIntervalSince1970 == 2_000_000_000
            })
        precondition(catalog!.limits.contains { $0.used == 84 && $0.minutes == 10_080 })
        print("PASS dynamic model list, reasoning efforts, plan and both rate-limit windows")

        func request(_ question: String, effort: String = "low") throws -> Result<String, Error> {
            var answer: Result<String, Error>?
            let job = server.send(
                prompt: question, model: model.id, effort: effort,
                progress: { text in
                    precondition(Thread.isMainThread && answer == nil && !text.contains("late"))
                    if question == "first" && text == "首段" {
                        try! Data().write(to: dir.appendingPathComponent("stream-seen"))
                    }
                },
                complete: { result in
                    precondition(Thread.isMainThread && answer == nil)
                    answer = result
                })
            return try withExtendedLifetime(job) {
                try wait(question) { answer != nil }
                precondition(job.reportedModel == (effort == "high" ? "alternate-id" : "actual-snapshot-01"))
                return answer!
            }
        }

        let first = try request("first").get()
        let second = try request("second", effort: "high").get()
        precondition(first == "首段完成" && second == first)
        try wait("token update and release of threads") { observedTokens && events("thread/unsubscribe") == 2 }
        precondition(events("launch") == 1 && events("initialize") == 1 && events("initialized") == 1)
        precondition(events("input first") == 1 && events("input second") == 1)
        print(
            "PASS two turns share one process, effort and model reach the peer, first chunk arrives before completion"
        )

        var receivedChunk = false
        let cancel = server.send(
            prompt: "cancel", model: model.id, effort: "low",
            progress: { text in
                precondition(!text.contains("late"))
                receivedChunk = true
            }, complete: { _ in fatalError("Cancelled request delivered a completion") })
        try wait("pending turn") { receivedChunk }
        cancel.cancel()
        try wait("turn interrupt") { events("turn/interrupt") == 1 }
        print("PASS cancelled turn interrupts the peer and suppresses late updates")

        guard case .failure = try request("crash") else { fatalError("Unexpected success after server exit") }
        server.refresh()
        try wait("server restart") { events("launch") == 2 && events("initialize") == 2 }
        let restored = try request("recovery").get()
        precondition(restored == first && events("launch") == 2)
        print("PASS child exit fails the pending request and a fresh server can answer again")
        func native(_ scope: CodexConversation?, _ prompt: String, using peer: CodexServer? = nil,
                    choice: String = "test-model", workspace: URL? = nil) throws -> Result<String, Error> {
            var result: Result<String, Error>?
            let job = (peer ?? server).send(prompt: prompt, model: choice, effort: "low",
                                            conversation: scope, workspace: workspace, progress: { _ in }) {
                precondition(result == nil)
                result = $0
            }
            return try withExtendedLifetime(job) {
                try wait("native request " + String(prompt.prefix(32))) { result != nil }
                return result!
            }
        }
        func thread(_ label: String) -> String {
            let data = try! String(contentsOf: dir.appendingPathComponent("events"), encoding: .utf8)
            let row = data.split(separator: "\n").last(where: { $0.hasPrefix("sent ") && $0.hasSuffix(" " + label) })
            precondition(row != nil, "no matching input " + label)
            return String(row!.split(separator: " ")[1])
        }
        let a = CodexConversation(), b = CodexConversation()
        _ = try native(a, "start-A").get()
        _ = try native(b, "start-B").get()
        _ = try native(a, "continue-A").get()
        _ = try native(nil, "isolated-probe").get()
        _ = try native(b, "continue-B").get()
        _ = try native(a, "still-A").get()
        precondition(thread("start-A") == thread("continue-A") && thread("continue-A") == thread("still-A"))
        precondition(thread("start-B") == thread("continue-B") && thread("still-A") != thread("continue-B"))
        precondition(![thread("start-A"),thread("start-B")].contains(thread("isolated-probe")))
        print("PASS native follow-ups, interleaved chats, isolated probe, stale turn notices ignored")

        let created = events("thread/start")
        _ = try native(a, "approved-directory").get()
        _ = try native(a, "approved-file").get()
        _ = try native(a, "switch-model", choice: "test-alternate").get()
        _ = try native(a, "switch-back").get()
        for turn in ["approved-directory","approved-file","switch-model","switch-back"] {
            precondition(thread(turn) == thread("start-A"))
        }
        guard case .failure = try native(b, "reject-native") else { fatalError("rejected turn succeeded") }
        _ = try native(b, "continue-after-rejection").get()
        precondition(events("input reject-native") == 1 && thread("continue-after-rejection") == thread("reject-native"))
        let paused = server.send(prompt: "cancel-native", model: model.id, effort: "low", conversation: b,
                                 progress: { _ in }, complete: { _ in fatalError("late completion") })
        try wait("active retained turn") { events("input cancel-native") == 1 }
        guard case .failure = try native(b, "overlap") else { fatalError("overlap accepted") }
        paused.cancel()
        try wait("cancel retained turn") { events("turn/interrupt") == 2 }
        _ = try native(b, "continue-after-cancel").get()
        precondition(thread("continue-after-cancel") == thread("cancel-native") && events("input overlap") == 0)
        precondition(events("thread/start") == created)
        print("PASS attachments, model/effort change, failure and cancellation all preserve the same thread")

        for n in 1...17 { _ = try native(a, "live-\(n)").get() }
        for _ in 1...2 { _ = try native(a, "long-answer").get() }
        _ = try native(a, "after-byte-limit").get()
        precondition(thread("start-A") == thread("live-17") && thread("live-17") == thread("after-byte-limit"))
        precondition(events("thread/start") == created)
        print("PASS over 12 turns and 128 KiB of output keep the original native conversation")
        let releases = events("thread/unsubscribe")
        server.discard(a)
        try wait("release only closed thread") { events("thread/unsubscribe") == releases + 1 }
        guard case .failure = try native(a, "closed-chat") else { fatalError("closed chat recreated") }
        precondition(events("input closed-chat") == 0 && events("thread/start") == created)

        let accountChange = dir.appendingPathComponent("other-account")
        try Data().write(to: accountChange)
        guard case .failure = try native(b, "private-latest") else { fatalError("changed account") }
        precondition(events("input private-latest") == 0 && events("thread/start") == created)
        let other = CodexConversation()
        _ = try native(other, "new-account").get()
        try fm.removeItem(at: accountChange)
        guard case .failure = try native(other, "other-private") else { fatalError("cross-account attachment") }
        precondition(events("input other-private") == 0)
        print("PASS explicit close and account change fail closed before writing any input")

        let short = CodexServer(executable: cli, idleTimeout: 0.10)
        defer { short.shutdown() }
        let live = CodexConversation()
        _ = try native(live, "before-idle", using: short).get()
        let launches = events("launch")
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        _ = try native(live, "after-idle", using: short).get()
        precondition(events("launch") == launches && thread("before-idle") == thread("after-idle"))
        guard case .failure = try native(live, "native-crash", using: short) else { fatalError("crashed chat") }
        let count = events("thread/start")
        guard case .failure = try native(live, "never-replay", using: short) else { fatalError("recreated chat") }
        precondition(events("thread/start") == count && events("input never-replay") == 0)
        _ = try native(CodexConversation(), "fresh-chat", using: short).get()
        precondition(events("thread/start") == count+1 && events("launch") == launches+1)
        print("PASS open native chat prevents idle shutdown; process loss requires an explicit new chat")

        let initial = CodexServer(executable: cli)
        let one = CodexConversation(), two = CodexConversation()
        var updates = 0
        one.onChange = { precondition(Thread.isMainThread); updates += 1 }
        precondition(one.persisted == nil)
        _ = try native(one, "save-one", using: initial).get()
        _ = try native(two, "save-two", using: initial).get()
        _ = try native(nil, "dont-save-probe", using: initial).get()
        initial.shutdown()
        precondition(updates == 2 && !(one.persisted ?? "").contains("fixture@example.invalid"))
        precondition(!fm.fileExists(atPath: dir.appendingPathComponent(thread("dont-save-probe")).path))
        let before = events("thread/start")
        let after = CodexServer(executable: cli)
        defer { after.shutdown() }
        func reopen(_ value: String?) -> CodexConversation {
            let chat = CodexConversation()
            chat.restore(value)
            return chat
        }
        let firstRestored = reopen(one.persisted), secondRestored = reopen(two.persisted)
        try Data().write(to: accountChange)
        guard case .failure = try native(firstRestored, "private-restore", using: after) else { fatalError("account mismatch") }
        try fm.removeItem(at: accountChange)
        guard case .failure = try native(reopen("invalid"), "bad-restore", using: after) else { fatalError("malformed id") }
        precondition(events("thread/resume") == 0 && events("input private-restore") == 0 && events("input bad-restore") == 0)
        let wrong = dir.appendingPathComponent("wrong-id")
        try Data().write(to: wrong)
        guard case .failure = try native(firstRestored, "wrong-restore", using: after) else { fatalError("wrong id") }
        try fm.removeItem(at: wrong)
        let missing = one.persisted!.replacingOccurrences(of: thread("save-one"), with: "missing-thread")
        guard case .failure = try native(reopen(missing), "missing-restore", using: after) else { fatalError("lost history") }
        precondition(events("input wrong-restore") == 0 && events("input missing-restore") == 0)
        _ = try native(secondRestored, "resume-two", using: after).get()
        _ = try native(firstRestored, "resume-one", using: after).get()
        _ = try native(firstRestored, "continue-one", using: after).get()
        precondition(thread("save-one") == thread("resume-one") && thread("resume-one") == thread("continue-one"))
        precondition(thread("save-two") == thread("resume-two") && thread("resume-two") != thread("continue-one"))
        precondition(events("thread/resume") == 4 && events("thread/start") == before)
        precondition(events("input save-one") == 1 && events("input save-two") == 1 && firstRestored.persisted == one.persisted)
        print("PASS app restart resumes original native IDs without replay; malformed, missing, mismatched or cross-account bindings fail closed")

        let ws = dir.appendingPathComponent("测试项目")
        let otherWS = dir.appendingPathComponent("other project")
        for url in [ws, otherWS] { try fm.createDirectory(at: url, withIntermediateDirectories: false) }
        let agentServer = CodexServer(executable: cli), chat = CodexConversation()
        _ = try native(chat, "readonly-first", using: agentServer).get()
        let firstID = thread("readonly-first"), binding = chat.persisted
        let starts = events("thread/start")
        var approvals = [String]()
        agentServer.onApproval = { request, answer in
            precondition(Thread.isMainThread && request.conversation === chat)
            precondition(request.workspace.path == ws.standardizedFileURL.resolvingSymlinksInPath().path)
            approvals.append(request.detail)
            let yes = request.detail.contains("echo test") || request.detail.contains("/tmp/fixture")
            DispatchQueue.main.async { answer(yes); answer(!yes) }
        }
        _ = try native(chat, "agent-approval", using: agentServer, workspace: ws).get()
        precondition(approvals.count == 5 && approvals[0].contains("test reason") && approvals[1].contains("file.txt"))
        precondition(approvals[4].contains("localhost") && events("decision 900 accept") == 1)
        _ = try native(chat, "readonly-no-approval", using: agentServer).get()
        precondition(approvals.count == 5)
        agentServer.onApproval = nil
        _ = try native(chat, "agent-no-handler", using: agentServer, workspace: otherWS).get()
        _ = try native(chat, "agent-new-folder", using: agentServer, workspace: ws).get()
        guard case .failure = try native(chat, "missing-workspace", using: agentServer, workspace: cli)
            else { fatalError("invalid workspace") }
        precondition(events("input missing-workspace") == 0)
        for name in ["invalid-sandbox", "wrong-workspace"] {
            let flag = dir.appendingPathComponent(name)
            try Data().write(to: flag)
            guard case .failure = try native(chat, "permission-bypass", using: agentServer, workspace: otherWS)
                else { fatalError("incorrect policy accepted") }
            try fm.removeItem(at: flag)
        }
        precondition(events("input permission-bypass") == 0 && events("thread/start") == starts)
        precondition(chat.persisted == binding)
        var delayed: ((Bool) -> Void)?
        agentServer.onApproval = { _, answer in delayed = answer }
        let pending = agentServer.send(prompt: "agent-cancel-approval", model: model.id, effort: "low",
                                       conversation: chat, workspace: ws, progress: { _ in },
                                       complete: { _ in fatalError("late approval") })
        let interrupts = events("turn/interrupt")
        try wait("pending permission") { delayed != nil }
        pending.cancel()
        try wait("cancel approval") { events("turn/interrupt") == interrupts + 1 }
        delayed?(true)
        precondition(events("decision 908 decline") == 3)
        _ = try native(chat, "agent-after-cancel", using: agentServer, workspace: ws).get()
        agentServer.shutdown()
        let restartChat = reopen(chat.persisted)
        _ = try native(restartChat, "readonly-on-restart", using: after).get()
        for label in ["agent-approval", "readonly-no-approval", "agent-no-handler", "agent-new-folder",
                      "agent-after-cancel", "readonly-on-restart"] {
            precondition(thread(label) == firstID)
        }
        precondition(events("thread/start") == starts && restartChat.persisted == binding)
        _ = try native(nil, "readonly-probe-with-workspace", using: after, workspace: ws).get()
        _ = try native(CodexConversation(), "agent-direct-start", using: after, workspace: ws).get()
        print("PASS one thread switches local workspaces and chat safely, approvals are per request, restart and probes remain read-only")
    }
}
