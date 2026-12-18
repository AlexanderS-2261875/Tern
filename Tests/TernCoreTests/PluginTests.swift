import Foundation
import Testing
@testable import TernCore

@Suite struct PluginTests {
    private let folder = URL(filePath: "/work/shop")

    @Test func dockerGroupsContainersByProject() {
        let output = """
        {"ID":"aaa","Names":"shop-db-1","Image":"postgres:17","State":"running","Status":"Up 2 hours","Ports":"0.0.0.0:5432->5432/tcp, [::]:5432->5432/tcp","Labels":"com.docker.compose.project=shop,com.docker.compose.project.working_dir=/work/shop"}
        {"ID":"bbb","Names":"shop-web-1","Image":"shop-web","State":"exited","Status":"Exited (1) 3 minutes ago","Ports":"","Labels":"com.docker.compose.project.working_dir=/work/shop,com.docker.compose.project=shop"}
        {"ID":"ccc","Names":"blog-web-1","Image":"nginx","State":"running","Status":"Up 1 day","Ports":"0.0.0.0:8080->80/tcp","Labels":"com.docker.compose.project=blog,com.docker.compose.project.working_dir=/work/blog"}
        {"ID":"ddd","Names":"my cache","Image":"redis","State":"paused","Status":"Up 1 day (Paused)","Ports":"6379/tcp","Labels":""}
        """
        let status = Plugin.docker.status(output: output, succeeded: true, folder: folder)
        #expect(status.sections.map(\.title) == ["This project", "blog", "Other containers"])
        let database = status.sections[0].items[0]
        #expect(database.title == "shop-db-1" && database.state == .on && database.detail == "Up 2 hours · postgres:17")
        #expect(database.actions.map(\.title) == ["Open localhost:5432", "Follow Logs", "Open Shell", "Restart", "Stop"])
        #expect(database.actions.last?.effect == .run(["stop", "shop-db-1"]))
        let web = status.sections[0].items[1]
        #expect(web.state == .off && web.actions.first?.effect == .run(["start", "shop-web-1"]))
        let cache = status.sections[2].items[0]
        #expect(cache.state == .problem && cache.actions.last?.effect == .terminal("docker logs --tail 200 'my cache'"))
    }

    @Test func dockerThatIsNotRunning() {
        let status = Plugin.docker.status(output: "", succeeded: false, folder: folder)
        #expect(status.note == "Docker is not running." && status.actions.first?.effect == .launch("Docker") && status.sections.isEmpty)
        #expect(Plugin.docker.status(output: "", succeeded: true, folder: folder).note == "No containers yet.")
    }

    @Test func portsAndQuoting() {
        #expect(Plugin.hostPorts("0.0.0.0:5432->5432/tcp, [::]:5432->5432/tcp, 127.0.0.1:54321-54322->80-81/tcp, 9000/tcp") == [5432])
        #expect(Plugin.hostPorts("0.0.0.0:8080->80/tcp, 0.0.0.0:8443->443/tcp") == [8080, 8443])
        #expect(Plugin.shellQuoted("web-1") == "web-1")
        #expect(Plugin.shellQuoted("it's; rm") == "'it'\\''s; rm'")
    }

    @Test func supabaseServicesAndKeys() {
        let output = "Stopped services: [imgproxy]\n{\"API_URL\":\"http://127.0.0.1:54321\",\"DB_URL\":\"postgresql://postgres:postgres@127.0.0.1:54322/postgres\",\"STUDIO_URL\":\"http://127.0.0.1:54323\",\"ANON_KEY\":\"eyJhbGciOiJIUzI1NiJ9.secret\"}"
        let status = Plugin.supabase.status(output: output, succeeded: true, folder: folder)
        #expect(status.actions.map(\.title) == ["Studio", "Stop"])
        #expect(status.sections.map(\.title) == ["Services", "Keys"])
        #expect(status.sections[0].items.map(\.title) == ["API", "Database", "Studio"])
        #expect(status.sections[0].items[1].actions.map(\.title) == ["Copy"])
        #expect(status.sections[0].items[2].actions.map(\.title) == ["Open in Browser", "Copy"])
        let key = status.sections[1].items[0]
        #expect(key.title == "Anon Key" && key.detail == "eyJhbG…" && key.actions.first?.effect == .copy("eyJhbGciOiJIUzI1NiJ9.secret"))
        #expect(Plugin.supabase.status(output: "", succeeded: false, folder: folder).actions.first?.effect == .terminal("supabase start"))
    }

    @Test func vercelAccountAndLink() throws {
        #expect(Plugin.vercel.status(output: "", succeeded: false, folder: folder).actions.first?.effect == .terminal("vercel login"))
        let unlinked = Plugin.vercel.status(output: "Vercel CLI 44.0.0\nada\n", succeeded: true, folder: folder)
        #expect(unlinked.actions.isEmpty && unlinked.sections[0].items[0].title == "Not linked" && unlinked.sections[1].items[0].title == "ada")

        let linked = FileManager.default.temporaryDirectory.appending(path: "tern-vercel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: linked.appending(path: ".vercel"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: linked) }
        try Data(#"{"projectId":"prj_1","orgId":"team_1","projectName":"shop"}"#.utf8).write(to: linked.appending(path: ".vercel/project.json"))
        let status = Plugin.vercel.status(output: "ada\n", succeeded: true, folder: linked)
        #expect(status.actions.map(\.effect) == [.terminal("vercel deploy"), .terminal("vercel deploy --prod")])
        #expect(status.sections[0].items[0].title == "shop" && status.sections[0].items[0].state == .on)
        #expect(Plugin.vercel.isUsed(in: linked) && !Plugin.docker.isUsed(in: linked) && !Plugin.tailscale.isUsed(in: linked))
    }

    @Test func tailscaleDevices() {
        let output = """
        {"BackendState":"Running","Self":{"ID":"a","HostName":"Mac","DNSName":"mac.tail1.ts.net.","OS":"macOS","TailscaleIPs":["100.1.1.1","fd7a::1"],"Online":true},
         "Peer":{"k1":{"ID":"b","HostName":"zeta","DNSName":"zeta.tail1.ts.net.","OS":"linux","TailscaleIPs":["100.1.1.3"],"Online":true},
                 "k2":{"ID":"c","HostName":"alpha","DNSName":"alpha.tail1.ts.net.","OS":"iOS","TailscaleIPs":["fd7a::2","100.1.1.2"],"Online":false}}}
        """
        let status = Plugin.tailscale.status(output: output, succeeded: true, folder: nil)
        #expect(status.sections.map(\.title) == ["This Mac", "Devices"])
        #expect(status.sections[0].items[0].detail == "100.1.1.1 · macOS" && status.sections[0].items[0].actions.map(\.title) == ["Copy Address", "Copy Name"])
        #expect(status.sections[1].items.map(\.title) == ["zeta", "alpha"])
        #expect(status.sections[1].items[0].actions.last?.effect == .terminal("ssh zeta.tail1.ts.net"))
        #expect(status.sections[1].items[1].state == .off && status.sections[1].items[1].detail == "100.1.1.2 · iOS")
        #expect(Plugin.tailscale.status(output: #"{"BackendState":"Stopped"}"#, succeeded: true, folder: nil).note == "Tailscale is not connected.")
    }
}
