import Foundation
import Testing

@testable import Herm

@MainActor
struct HermNetworkPathTests {
    @Test func remoteRetryWaitsOnlyWhileThePathIsOffline() async {
        let path = HermNetworkPath()
        var gateway = GatewayConnectionSettings()
        gateway.mode = .remote
        gateway.remoteURL = "https://example.com"
        for status in [HermNetworkPath.Status.online, .constrained, .checking] {
            path.update(.offline)
            var resumed = false
            let (started, signal) = AsyncStream<Void>.makeStream()
            let retry = Task {
                signal.finish()
                await path.waitForPath(to: gateway)
                resumed = true
            }
            var iterator = started.makeAsyncIterator()
            await iterator.next()
            #expect(!resumed)
            path.update(status)
            await retry.value
            #expect(resumed)
        }
    }

    @Test func cancellingAnOfflineWaitDoesNotRequireAPathChange() async {
        let path = HermNetworkPath()
        path.update(.offline)
        var gateway = GatewayConnectionSettings()
        gateway.mode = .ssh
        gateway.sshHost = "example.com"
        let retry = Task { await path.waitForPath(to: gateway) }
        await Task.yield()
        retry.cancel()
        await retry.value
        #expect(path.blocks(gateway))
    }

    @Test func localAndLoopbackRetriesNeverNeedAnExternalNetwork() async {
        let path = HermNetworkPath()
        path.update(.offline)
        var gateway = GatewayConnectionSettings()
        await path.waitForPath(to: gateway)
        gateway.mode = .remote
        gateway.remoteURL = "http://127.0.0.1:8642"
        await path.waitForPath(to: gateway)
        gateway.mode = .ssh
        gateway.sshHost = "localhost"
        await path.waitForPath(to: gateway)
        #expect(path.status == .offline)
    }
}
