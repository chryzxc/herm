// Bundled from Hermes Desktop's MIT-licensed, Electron-free SSH lifecycle.
import { createInterface } from 'node:readline'
import { SshConnection, pickLocalPort, redactSecrets } from '@hermes-desktop/ssh-connection'
import * as posix from '@hermes-desktop/remote-lifecycle'
import { detectRemotePlatform, connectWindowsRemote, helper, probeWindowsRemote, validLock, terminateOwnedWindowsDashboardForUpdate } from '@hermes-desktop/windows-remote-lifecycle'
import { adoptServedDashboardToken, extractInjectedDashboardToken } from '@hermes-desktop/dashboard-token'
import { backendProfileArg } from '@hermes-desktop/profile-id-guard'
import { normalizeSshConfig } from '@hermes-desktop/connection-config'

let ssh: any
let backend: any
let ownershipId: string
const abort = new AbortController()

async function json(base: string, path: string, token: string) {
  const response = await fetch(base + path, { headers: { Authorization: `Bearer ${token}` }, redirect: 'error', signal: AbortSignal.timeout(10_000) })
  if (!response.ok) throw Object.assign(new Error(`Hermes returned HTTP ${response.status}.`), { status: response.status })
  return response.json()
}

async function resumeBackend(platform: any, config: any) {
  const cannotResume = () => new Error('Hermes did not provide a verifiable session for the existing SSH backend. It was left running.')
  let lock: any
  let pythonPath: string | undefined
  if (platform.os === 'Windows') {
    const runtime = await probeWindowsRemote(ssh, config.remoteHermesPath || '')
    lock = await helper(ssh, runtime, 'read-lock', [ownershipId])
    if (!lock) return null
    if (!validLock(lock, ownershipId)) throw cannotResume()
    const state = await helper(ssh, runtime, 'process-state',
      [String(lock.pid), String(lock.creationTimeNs), lock.hermesPath, lock.spawnNonce])
    if (!state || state.indeterminate) throw cannotResume()
    if (state.alive === false) return null
    if (state.owned !== true) throw cannotResume()
    pythonPath = runtime.python
  } else {
    lock = await posix.readLockfile(ssh, ownershipId)
    if (!lock) return null
    if (posix.isLockfileSkew(lock)) throw cannotResume()
    if (!await posix.remotePidAlive(ssh, lock.pid)) return null
  }
  if (lock.port === 0 || lock.profile !== (config.remoteProfile || '')) throw cannotResume()
  const localPort = await posix.openForward({ pickLocalPort, forward: (local, remote) => ssh.forward(local, remote) }, lock.port)
  const baseUrl = `http://127.0.0.1:${localPort}`
  try {
    const response = await fetch(baseUrl + '/', { redirect: 'error', signal: AbortSignal.timeout(3_000) })
    if (!response.ok) throw cannotResume()
    const token = extractInjectedDashboardToken(await response.text())
    if (!token || posix.fingerprintToken(token) !== lock.tokenFingerprint) throw cannotResume()
    const proof = await json(baseUrl, '/api/ssh/ownership', token)
    if (posix.classifySshReuseProof(proof, lock.spawnNonce) !== 'authenticated-ok') throw cannotResume()
    abort.signal.throwIfAborted()
    return { ...lock, baseUrl, token, platform, pythonPath }
  } catch {
    // The outer cleanup closes the tunnel only. Never replace a backend on failed authentication.
    throw cannotResume()
  }
}

async function close(stopRemoteBackend: boolean) {
  abort.abort()
  if (!ssh) return
  try {
    if (!stopRemoteBackend) return
    if (backend?.platform?.os === 'Windows') {
      await terminateOwnedWindowsDashboardForUpdate(ssh, { hermesHome: backend.hermesHome, hermesPath: backend.hermesPath, python: backend.pythonPath }, backend)
    } else {
      await posix.disconnect(ssh, ownershipId)
    }
  } finally { await ssh.close(); ssh = null; backend = null }
}

async function connect(config: any) {
  if (ssh) throw new Error('SSH connection already exists.')
  ownershipId = config.ownershipId
  if (!/^[0-9a-f]{32}$/.test(ownershipId)) throw new Error('Invalid SSH ownership identity.')
  const target = normalizeSshConfig({ ...config, mode: 'ssh', port: config.port === 22 ? undefined : config.port })
  ssh = new SshConnection(target, {
    sshBinary: '/usr/bin/ssh', ownershipId, scope: ownershipId, rememberLog: () => {}
  })
  try {
    await ssh.open({ signal: abort.signal })
    const platform = await detectRemotePlatform(ssh, config.remoteHermesPath || '')
    const lifecycle = platform.os === 'Windows' ? connectWindowsRemote : posix.connect
    backend = await resumeBackend(platform, config) ?? await lifecycle({
      ssh, platform, ownershipId, profile: config.remoteProfile || '', remoteHermesPath: config.remoteHermesPath || '',
      forward: (local: number, remote: number) => ssh.forward(local, remote),
      cancelForward: (local: number, remote: number) => ssh.cancelForward(local, remote), pickLocalPort,
      signal: abort.signal, rememberLog: () => {}, adoptServedToken: adoptServedDashboardToken,
      waitForHermes: async (base: string, token: string) => {
        for (let attempt = 0; attempt < 60; attempt++) {
          abort.signal.throwIfAborted()
          try { await json(base, '/api/status', token); return } catch (error) {
            if (attempt === 59 || error.status === 401 || error.status === 403) throw error
            await new Promise(resolve => setTimeout(resolve, 500))
          }
        }
      },
      probeReuseProof: async (base: string, token: string, nonce: string) => {
        try { return posix.classifySshReuseProof(await json(base, '/api/ssh/ownership', token), nonce) }
        catch (error) { if ([401, 403, 404].includes(error.status)) return 'authenticated-stale'; throw error }
      }
    })
    backend.profile = backendProfileArg(config.remoteProfile || '') ?? ''
    return { baseUrl: backend.baseUrl, token: backend.token, version: backend.hermesVersion || '', platform: platform.os }
  } catch (error) { await close(false).catch(() => {}); throw error }
}

const input = createInterface({ input: process.stdin })
let work = Promise.resolve()
input.on('line', line => {
  work = work.then(async () => {
    let message: any
    try {
      message = JSON.parse(line)
      const result = message.command === 'connect' ? await connect(message.config) : message.command === 'close' ? await close(true) : (() => { throw new Error('Unsupported SSH command.') })()
      process.stdout.write(JSON.stringify({ id: message.id, result: result || {} }) + '\n')
    } catch (error) {
      process.stdout.write(JSON.stringify({ id: message?.id, error: redactSecrets(String(error.message || 'SSH connection failed.')) }) + '\n')
    }
  })
})
// Losing the client (including on quit) only releases the tunnel.
input.on('close', () => { abort.abort(); void work.finally(async () => { await close(false).catch(() => {}); process.exit() }) })
process.on('SIGTERM', () => { void close(false).finally(() => process.exit()) })
