package app.fubiao.mobile

import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.nio.file.Files
import java.util.concurrent.TimeUnit

/**
 * 与本 worktree 下真实本地多用户服务端联调（临时 PostgreSQL + SHIYE_MULTI_USER=true + 本地 smtpstub）：
 * 不连线上、不发真实邮件；两个账号走完健康检查、旧客户端拒绝、邮箱登录、认领、/v1/account、
 * 收录同步、带未传内容换账号、换回并补传，结束后彻底停掉所有子进程并删掉临时目录。
 */
class MultiUserLocalServerIntegrationTest {

    private fun findRepoRoot(): File? =
        generateSequence(File(checkNotNull(System.getProperty("user.dir")))) { it.parentFile }
            .firstOrNull { File(it, "server/shiye/api.py").isFile && File(it, "server/tests/smtpstub.py").isFile }

    private fun commandAvailable(cmd: String): Boolean = runCatching {
        val proc = ProcessBuilder("which", cmd).redirectErrorStream(true).start()
        proc.waitFor(5, TimeUnit.SECONDS) && proc.exitValue() == 0
    }.getOrDefault(false)

    private class LocalTokenVault : TokenVault {
        private var token = ""
        private var baseUrl = ""
        private var serverId = ""
        private var deviceId = ""
        private var accountId = ""

        override fun readToken(): String = token
        override fun write(token: String, baseUrl: String, serverId: String, deviceId: String, accountId: String) {
            this.token = token; this.baseUrl = baseUrl; this.serverId = serverId
            this.deviceId = deviceId; this.accountId = accountId
        }
        override fun writeMetadata(baseUrl: String, serverId: String, deviceId: String, accountId: String) {
            this.baseUrl = baseUrl; this.serverId = serverId
            this.deviceId = deviceId; this.accountId = accountId
        }
        override fun baseUrl(): String = baseUrl
        override fun serverId(): String = serverId
        override fun deviceId(): String = deviceId
        override fun accountId(): String = accountId
        override fun clearToken() { token = "" }
        override fun wipeAll() { token = ""; baseUrl = ""; serverId = ""; deviceId = ""; accountId = "" }
    }

    private class LocalAuxPrefs : SpaceAuxiliaryPrefs {
        private val recordings = LinkedHashMap<String, String>()
        private val drafts = LinkedHashMap<String, String>()
        override fun pendingRecordingEntries(): Map<String, String> = LinkedHashMap(recordings)
        override fun putRecordingEntries(entries: Map<String, String>) { entries.forEach { (k, v) -> recordings.putIfAbsent(k, v) } }
        override fun clearRecordingEntries() { recordings.clear() }
        override fun readingDraftEntries(): Map<String, String> = LinkedHashMap(drafts)
        override fun putReadingDraftEntries(entries: Map<String, String>) { entries.forEach { (k, v) -> drafts.putIfAbsent(k, v) } }
        override fun clearReadingDraftEntries() { drafts.clear() }
        override fun deleteAllPrefs() { recordings.clear(); drafts.clear() }
    }

    @Test
    fun twoAccountsEndToEndAgainstRealLocalMultiUserServer() = runBlocking {
        val repoRoot = findRepoRoot()
        assumeTrue("未找到 server/ 目录，跳过本地服务端联调", repoRoot != null)
        assumeTrue("缺少 initdb/pg_ctl/uv，跳过本地服务端联调",
            commandAvailable("initdb") && commandAvailable("pg_ctl") && commandAvailable("uv"))

        val serverDir = File(repoRoot!!, "server")
        val tmpRoot = Files.createTempDirectory("fubiao-mu-android-it-").toFile()
        val pgDir = File(tmpRoot, "pg")
        val clientFilesDir = File(tmpRoot, "client-files").apply { mkdirs() }
        val clientCacheDir = File(tmpRoot, "client-cache").apply { mkdirs() }

        val runnerScript = File(tmpRoot, "run_local_mu_server.py")
        runnerScript.writeText(
            """
            import json, os, re, signal, socket, subprocess, sys, threading, time
            from pathlib import Path

            tmp = Path(sys.argv[1])
            server_dir = Path(sys.argv[2])
            sys.path.insert(0, str(server_dir / "tests"))
            from smtpstub import Smtp

            def free_port():
                with socket.socket() as s:
                    s.bind(("127.0.0.1", 0))
                    return s.getsockname()[1]

            pg_port = free_port()
            api_port = free_port()
            pg_dir = tmp / "pg"
            data_dir = tmp / "data"
            data_dir.mkdir(parents=True, exist_ok=True)
            mail_file = tmp / "mails.jsonl"

            smtp = Smtp(tmp)
            orig_wait = smtp.messages

            def mail_watcher():
                seen = 0
                while not stop_event.is_set():
                    while seen < len(smtp.messages):
                        msg = smtp.messages[seen]
                        seen += 1
                        body = msg.get_content()
                        m = re.search(r"\b(\d{6})\b", body)
                        if m:
                            with mail_file.open("a", encoding="utf-8") as f:
                                f.write(json.dumps({"to": msg["To"], "code": m.group(1)}) + "\n")
                                f.flush()
                    time.sleep(0.02)

            stop_event = threading.Event()
            threading.Thread(target=mail_watcher, daemon=True).start()

            subprocess.run(["initdb", "-D", str(pg_dir), "-U", "shiye", "-A", "trust", "-E", "UTF8", "--locale=C"],
                           check=True, capture_output=True)
            subprocess.run(["pg_ctl", "-D", str(pg_dir), "-w", "-l", str(tmp / "pg.log"), "-o",
                            f"-p {pg_port} -c listen_addresses=127.0.0.1 -c unix_socket_directories='' -c fsync=off",
                            "start"], check=True, capture_output=True)

            for k in [k for k in os.environ if k.startswith("SHIYE_")]:
                del os.environ[k]
            os.environ.update({
                "SHIYE_DATABASE_URL": f"postgresql://shiye@127.0.0.1:{pg_port}/postgres",
                "SHIYE_DATA_DIR": str(data_dir),
                "SHIYE_PUBLIC_BASE_URL": f"http://127.0.0.1:{api_port}",
                "SHIYE_MULTI_USER": "true",
                "SHIYE_SMTP_HOST": "127.0.0.1",
                "SHIYE_SMTP_PORT": str(smtp.port),
                "SHIYE_SMTP_FROM": "login@example.test",
                "SHIYE_SMTP_CA_FILE": str(smtp.pem),
                "SHIYE_LOGIN_EMAIL_INTERVAL_SECONDS": "0",
                "SHIYE_ADMIN_TOKEN": "it-admin-token",
            })

            from shiye import db, login
            db.migrate()

            invite_a = login.new_invite_code()
            invite_b = login.new_invite_code()
            with db.control_tx() as c:
                for code in (invite_a, invite_b):
                    c.execute("INSERT INTO invites (code_hash, plan) VALUES (%s, %s)",
                              (login.invite_hash(code), "trial"))

            import uvicorn
            from shiye.api import app
            config = uvicorn.Config(app, host="127.0.0.1", port=api_port, log_level="warning")
            server = uvicorn.Server(config)

            def watch_stdin():
                try:
                    sys.stdin.read()
                except Exception:
                    pass
                server.should_exit = True

            threading.Thread(target=watch_stdin, daemon=True).start()
            t = threading.Thread(target=server.run, daemon=True)
            t.start()

            # 等待 uvicorn 开始监听
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                try:
                    with socket.create_connection(("127.0.0.1", api_port), timeout=0.2):
                        break
                except OSError:
                    time.sleep(0.05)

            print(json.dumps({
                "base_url": f"http://127.0.0.1:{api_port}",
                "invite_a": invite_a,
                "invite_b": invite_b,
                "mail_file": str(mail_file),
            }), flush=True)

            t.join()
            stop_event.set()
            smtp.shutdown()
            smtp.server_close()
            subprocess.run(["pg_ctl", "-D", str(pg_dir), "-m", "fast", "stop"], capture_output=True)
            """.trimIndent()
        )

        var serverProc: Process? = null
        try {
            val pb = ProcessBuilder("uv", "run", "python", runnerScript.absolutePath, tmpRoot.absolutePath, serverDir.absolutePath)
                .directory(serverDir)
                .redirectError(File(tmpRoot, "runner.stderr.log"))
            serverProc = pb.start()

            val stdout = BufferedReader(InputStreamReader(serverProc.inputStream, Charsets.UTF_8))
            val readyLine = stdout.readLine()
            if (readyLine == null) {
                val err = File(tmpRoot, "runner.stderr.log").takeIf { it.isFile }?.readText().orEmpty()
                fail("本地多用户服务端未正常启动：$err")
            }
            val ready = JSONObject(readyLine)
            val baseUrl = ready.getString("base_url")
            val inviteA = ready.getString("invite_a")
            val inviteB = ready.getString("invite_b")
            val mailFile = File(ready.getString("mail_file"))

            fun waitCode(recipient: String, expectedIndex: Int): String {
                val deadline = System.currentTimeMillis() + 10_000L
                while (System.currentTimeMillis() < deadline) {
                    if (mailFile.isFile) {
                        val lines = mailFile.readLines(Charsets.UTF_8).filter(String::isNotBlank).map(::JSONObject)
                        val matches = lines.filter { recipient in it.str("to") }
                        if (matches.size >= expectedIndex) return matches[expectedIndex - 1].str("code")
                    }
                    Thread.sleep(30)
                }
                fail("超时未收到发往 $recipient 的验证码邮件")
                error("unreachable")
            }

            // 构建真实客户端存储/空间控制层 + 真实 OkHttpClient
            val dataMap = LinkedHashMap<AccountSpace, AccountIsolationAndProtocolTest.TestSpaceData>()
            val vaultMap = LinkedHashMap<AccountSpace, LocalTokenVault>()
            val auxMap = LinkedHashMap<AccountSpace, LocalAuxPrefs>()
            val deleted = LinkedHashSet<String>()
            val pointer = ActiveSpacePointer(File(clientFilesDir, ActiveSpacePointer.FILE_NAME))

            fun dataFor(space: AccountSpace) = synchronized(dataMap) {
                dataMap.getOrPut(space) {
                    AccountIsolationAndProtocolTest.TestSpaceData(space, SpaceLayout(space, clientFilesDir, clientCacheDir))
                }
            }
            fun vaultFor(space: AccountSpace) = synchronized(vaultMap) { vaultMap.getOrPut(space) { LocalTokenVault() } }
            fun auxFor(space: AccountSpace) = synchronized(auxMap) { auxMap.getOrPut(space) { LocalAuxPrefs() } }

            val hooks = object : SpaceSystemHooks {
                override fun cancelWork(space: AccountSpace) {}
                override fun scheduleWork(space: AccountSpace) {}
                override fun clearRemindersAndNotifications(space: AccountSpace) {}
                override fun refreshReminders(space: AccountSpace) {}
                override fun clearTransientCaches() {}
                override fun resetInMemoryState() {}
                override fun refreshWidget() {}
                override fun closeAndDeleteDatabase(space: AccountSpace) { synchronized(dataMap) { dataMap.remove(space) } }
                override fun markSpaceDeleted(space: AccountSpace) { synchronized(deleted) { deleted.add(space.spaceId) } }
                override fun unmarkSpaceDeleted(space: AccountSpace) { synchronized(deleted) { deleted.remove(space.spaceId) } }
            }
            val controller = SpaceController(clientFilesDir, clientCacheDir, pointer, ::dataFor, ::vaultFor, ::auxFor, hooks)
            val runtime = object : NetworkRuntime {
                override fun dataFor(space: AccountSpace): SpaceData = dataFor(space)
                override fun vaultFor(space: AccountSpace): TokenVault = vaultFor(space)
                override fun activeSpace(): AccountSpace = controller.activeSpace()
                override fun isSpaceDeleted(space: AccountSpace): Boolean = synchronized(deleted) { space.spaceId in deleted }
                override fun activateSpace(space: AccountSpace) { controller.switchTo(space) }
                override fun refreshReminders(space: AccountSpace) {}
                override fun canNotify(): Boolean = true
                override fun deviceName(): String = "LocalIntegrationPixel"
                override fun appVersion(): String = "1.1.0-it"
                override fun timezone(): String = "Asia/Shanghai"
            }
            val realClient = OkHttpClient.Builder()
                .connectTimeout(10, TimeUnit.SECONDS)
                .readTimeout(20, TimeUnit.SECONDS)
                .build()
            fun network(space: AccountSpace = controller.activeSpace()): Network =
                Network(space = space, data = dataFor(space), vault = vaultFor(space), runtime = runtime, client = realClient)

            // 1. /v1/health 识别多用户 login_method == email
            val health = network().fetchHealth(baseUrl)
            assertEquals(LoginMethod.Email, health.loginMethod)
            assertTrue(health.serverId.isNotBlank())

            // 2. 验证未声明 account_isolation 的旧客户端会被服务端 409 client_upgrade_required 拒绝
            val legacyClaim = Request.Builder()
                .url("$baseUrl/v1/pairing/claim")
                .post(
                    Protocol.claimBody("AAAA-BBBB", uuid(), "OldPhone", "1.0.0", "Asia/Shanghai", accountIsolation = false)
                        .toString()
                        .toRequestBody("application/json; charset=utf-8".toMediaType())
                )
                .build()
            realClient.newCall(legacyClaim).execute().use { resp ->
                assertEquals(409, resp.code)
                val body = JSONObject(resp.body!!.string())
                assertEquals("client_upgrade_required", body.getJSONObject("error").str("code"))
            }

            // 3. 账号甲（alice@example.test）邮箱登录 -> 收本地假 SMTP 验证码 -> 校验 -> 认领 -> 进入甲空间
            val codeRespA = network().requestEmailCode(baseUrl, "alice@example.test", inviteA)
            assertEquals("accepted", codeRespA.status)
            val codeA = waitCode("alice@example.test", 1)
            val accountA = network().loginWithEmail(baseUrl, "alice@example.test", codeA, inviteA)
            assertEquals(accountA, controller.activeSpace())
            assertEquals(accountA, pointer.read())

            val infoA = network(accountA).fetchAccount()
            assertEquals(accountA.accountId, infoA.accountId)
            assertEquals("alice@example.test", infoA.email)
            assertTrue(infoA.limits.storageBytes > 0L)

            // 4. 甲收录第一条并同步到真实服务端
            val recA1 = Capture.record("甲的第一条云端记录", "", "", false, Kind.idea)
            dataFor(accountA).enqueueCreate(recA1)
            assertTrue(network(accountA).sync(manual = true))
            assertTrue(dataFor(accountA).pending().isEmpty())

            // 5. 甲离线收录第二条（带附件和草稿，不先上传）
            val attIdA = uuid()
            val attFileA = dataFor(accountA).attachment(attIdA)
            val attBytesA = "alice-local-attachment-payload".toByteArray()
            attFileA.writeBytes(attBytesA)
            val shaA = MediaImport.sha256(attFileA)
            val attDraftA = DraftAttachment(attIdA, "file", "alice.txt", "text/plain", attFileA.length(), shaA)
            val recA2 = Capture.record("甲的离线待传记录", "", "", false, Kind.note, listOf(attDraftA))
            dataFor(accountA).enqueueCreate(recA2)
            dataFor(accountA).saveQuickDraft(QuickDraft(text = "甲未发送草稿"))
            assertEquals(1, controller.countUnsent(accountA).pendingRecords)

            // 6. 账号乙（bob@example.test）邮箱登录 -> 进入乙空间
            val codeRespB = network().requestEmailCode(baseUrl, "bob@example.test", inviteB)
            assertEquals("accepted", codeRespB.status)
            val codeB = waitCode("bob@example.test", 1)
            val accountB = network().loginWithEmail(baseUrl, "bob@example.test", codeB, inviteB)
            assertNotEquals(accountA.accountId, accountB.accountId)
            assertEquals(accountB, controller.activeSpace())
            assertEquals(accountB, pointer.read())

            val infoB = network(accountB).fetchAccount()
            assertEquals(accountB.accountId, infoB.accountId)
            assertEquals("bob@example.test", infoB.email)

            // 乙本机不含甲的任何记录、待传、草稿和附件
            assertTrue(dataFor(accountB).records().isEmpty())
            assertTrue(dataFor(accountB).pending().isEmpty())
            assertEquals("", dataFor(accountB).quickDraft().text)
            assertFalse(dataFor(accountB).attachment(attIdA).exists())

            // 乙收录并同步 B1，检查真实服务端乙的条目里只有 B1（没有甲的 A1/A2）
            val recB1 = Capture.record("乙的专属记录", "", "", false, Kind.idea)
            dataFor(accountB).enqueueCreate(recB1)
            assertTrue(network(accountB).sync(manual = true))
            val serverItemsB = network(accountB).get("/items").objects("items").map { it.str("id") }
            assertEquals(listOf(recB1.str("id")), serverItemsB)

            // 7. 换回甲空间：甲的离线待传 A2、附件和草稿都还在，同步后成功上传到甲的服务端 schema
            controller.switchTo(accountA)
            assertEquals(accountA, pointer.read())
            assertEquals(1, dataFor(accountA).pending().size)
            assertEquals("甲未发送草稿", dataFor(accountA).quickDraft().text)
            assertTrue(dataFor(accountA).attachment(attIdA).isFile)
            assertTrue(network(accountA).sync(manual = true))
            assertTrue(dataFor(accountA).pending().isEmpty())

            // 核对真实服务端数据完全隔离：甲有 A1+A2（无 B1），且附件为 ready；乙仍只有 B1（无 A1/A2）
            val serverItemsA = network(accountA).get("/items").objects("items")
            assertEquals(setOf(recA1.str("id"), recA2.str("id")), serverItemsA.map { it.str("id") }.toSet())
            val serverA2 = serverItemsA.single { it.str("id") == recA2.str("id") }
            assertEquals("ready", serverA2.objects("attachments").single().str("state"))

            controller.switchTo(accountB)
            val serverItemsBAgain = network(accountB).get("/items").objects("items").map { it.str("id") }
            assertEquals(listOf(recB1.str("id")), serverItemsBAgain)
        } finally {
            runCatching { serverProc?.outputStream?.close() }
            if (serverProc != null && !serverProc.waitFor(5, TimeUnit.SECONDS)) {
                serverProc.destroy()
                if (!serverProc.waitFor(3, TimeUnit.SECONDS)) {
                    serverProc.destroyForcibly()
                    serverProc.waitFor(3, TimeUnit.SECONDS)
                }
            }
            if (File(pgDir, "postmaster.pid").exists()) {
                runCatching {
                    ProcessBuilder("pg_ctl", "-D", pgDir.absolutePath, "-m", "immediate", "stop")
                        .redirectErrorStream(true)
                        .start()
                        .waitFor(5, TimeUnit.SECONDS)
                }
            }
            tmpRoot.deleteRecursively()
        }
    }
}
