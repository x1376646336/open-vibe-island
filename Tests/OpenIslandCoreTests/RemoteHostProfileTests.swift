import Foundation
import Testing
@testable import OpenIslandCore

struct RemoteHostProfileTests {
    @Test
    func commandBuilderFormatsDeployTunnelAndConfigSnippets() {
        let profile = RemoteHostProfile(
            alias: "gpu-dev",
            user: "ubuntu",
            host: "10.20.30.40",
            port: 2222,
            identityFile: "~/.ssh/id ed25519",
            remoteSocketPath: "/tmp/custom.sock",
            agentScope: .all
        )

        #expect(profile.displayTitle == "gpu-dev")
        #expect(profile.sshDestination == "ubuntu@10.20.30.40")

        let deploy = RemoteSSHCommandBuilder.deployCommand(
            for: profile,
            scriptPath: "./scripts/remote-setup.sh",
            defaultSocketPath: "/tmp/open-island-501.sock"
        )
        #expect(deploy.contains("--port 2222"))
        #expect(deploy.contains("--identity '~/.ssh/id ed25519'"))
        #expect(deploy.contains("--source all"))
        #expect(deploy.contains("--socket /tmp/custom.sock"))
        #expect(deploy.hasSuffix("ubuntu@10.20.30.40"))

        let tunnel = RemoteSSHCommandBuilder.tunnelCommand(
            for: profile,
            localSocketPath: "/tmp/open-island-501.sock"
        )
        #expect(tunnel == "ssh -p 2222 -i '~/.ssh/id ed25519' -o ExitOnForwardFailure=yes -R /tmp/custom.sock:/tmp/open-island-501.sock ubuntu@10.20.30.40")

        let configBlock = RemoteSSHCommandBuilder.sshConfigBlock(
            for: profile,
            localSocketPath: "/tmp/open-island-501.sock"
        )
        #expect(configBlock.contains("Host gpu-dev"))
        #expect(configBlock.contains("    HostName 10.20.30.40"))
        #expect(configBlock.contains("    User ubuntu"))
        #expect(configBlock.contains("    Port 2222"))
        #expect(configBlock.contains("    IdentityFile ~/.ssh/id ed25519"))
        #expect(configBlock.contains("    RemoteForward /tmp/custom.sock /tmp/open-island-501.sock"))
    }

    @Test
    func sshConfigDiscoveryParsesConcreteHostsAndSkipsWildcards() {
        let sample = """
        # Global defaults should not be imported
        Host *
            ServerAliveInterval 60

        Host gpu-box *.internal
            HostName 192.168.10.99 # training server
            User alice
            Port 2202
            IdentityFile "~/.ssh/id_gpu"

        Match host *.corp
            User corpuser

        Host ml-node
            User=bob
        """

        let hosts = SSHConfigHostDiscovery.parse(sample)
        #expect(hosts.count == 2)

        #expect(hosts[0].alias == "gpu-box")
        #expect(hosts[0].host == "192.168.10.99")
        #expect(hosts[0].user == "alice")
        #expect(hosts[0].port == 2202)
        #expect(hosts[0].identityFile == "~/.ssh/id_gpu")

        #expect(hosts[1].alias == "ml-node")
        #expect(hosts[1].host == "ml-node")
        #expect(hosts[1].user == "bob")
        #expect(hosts[1].port == 22)
    }

    @Test
    func preflightParserInterpretsReachableAndFailureStates() {
        let okOutput = """
        OPEN_ISLAND_PY=Python 3.11.9
        OPEN_ISLAND_SOCK=1
        OPEN_ISLAND_HOOK=1
        OPEN_ISLAND_UNLINK=StreamLocalBindUnlink yes
        """
        let okReport = RemoteSSHPreflightRunner.parsePreflightOutput(
            okOutput,
            destination: "alice@gpu-box",
            exitStatus: 0,
            timedOut: false
        )
        #expect(okReport.reachable == true)
        #expect(okReport.pythonVersion == "Python 3.11.9")
        #expect(okReport.forwardedSocketPresent == true)
        #expect(okReport.hookScriptPresent == true)
        #expect(okReport.streamLocalBindUnlinkEnabled == true)

        let timeoutReport = RemoteSSHPreflightRunner.parsePreflightOutput(
            "",
            destination: "alice@gpu-box",
            exitStatus: -1,
            timedOut: true
        )
        #expect(timeoutReport.reachable == false)
        #expect(timeoutReport.rawError == "SSH connection timed out")

        let noUnlink = RemoteSSHPreflightRunner.parsePreflightOutput(
            "OPEN_ISLAND_PY=\nOPEN_ISLAND_SOCK=0\nOPEN_ISLAND_HOOK=0\nOPEN_ISLAND_UNLINK=StreamLocalBindUnlink no\n",
            destination: "alice@gpu-box",
            exitStatus: 0,
            timedOut: false
        )
        #expect(noUnlink.reachable == true)
        #expect(noUnlink.pythonVersion == nil)
        #expect(noUnlink.forwardedSocketPresent == false)
        #expect(noUnlink.hookScriptPresent == false)
        #expect(noUnlink.streamLocalBindUnlinkEnabled == false)
    }
}
