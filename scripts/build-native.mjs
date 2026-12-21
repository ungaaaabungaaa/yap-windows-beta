#!/usr/bin/env node
// Builds the Swift native app and packages it as a signed macOS app bundle (Yap.app).
//
// Usage:
//   node scripts/build-native.mjs              # builds dist/Yap.app
//   node scripts/build-native.mjs --install    # builds and installs to /Applications/Yap.app
//   YAP_APP_DIR=/custom/dir node scripts/build-native.mjs
//   YAP_CODESIGN_IDENTITY="..." node scripts/build-native.mjs
//   YAP_SKIP_MLX=1 node scripts/build-native.mjs   # skip the MLX helper (llama-server fallback only)

import { execFileSync, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  chmodSync,
  cpSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import path from 'node:path'
import { sourceHash } from './source-hash.mjs'

const args = new Set(process.argv.slice(2))
const installMode = args.has('--install')

const root = path.resolve(import.meta.dirname, '..')
const native = path.join(root, 'native')
const outDir = process.env.YAP_APP_DIR ?? (installMode ? '/Applications' : path.join(root, 'dist'))
const target = path.join(outDir, 'Yap.app')
const support = path.join(homedir(), 'Library', 'Application Support', 'yap')
// Keep Swift's build folder in Caches so incremental rebuilds stay fast.
const scratch = path.join(homedir(), 'Library', 'Caches', 'yap', 'build')
const staging = path.join(tmpdir(), `yap-build-${process.pid}`)
const app = path.join(staging, 'Yap.app')
const { version: pkgVersion } = JSON.parse(readFileSync(path.join(root, 'package.json'), 'utf8'))
const version = process.env.YAP_VERSION || pkgVersion
const requireSigning = process.env.YAP_REQUIRE_SIGNING === '1' || process.env.YAP_REQUIRE_SIGNING === 'true'
const requireModels = process.env.YAP_REQUIRE_MODELS === '1' || process.env.YAP_REQUIRE_MODELS === 'true'
// Production builds (YAP_REQUIRE_MODELS) must ship the MLX helper; dev builds warn and fall back.
const requireMLX = process.env.YAP_REQUIRE_MLX
  ? process.env.YAP_REQUIRE_MLX === '1' || process.env.YAP_REQUIRE_MLX === 'true'
  : requireModels
const skipMLX = process.env.YAP_SKIP_MLX === '1' || process.env.YAP_SKIP_MLX === 'true'

const BUNDLE_ID = 'com.yap-dictate.app'
const EXECUTABLE = 'Yap'
const entitlements = path.join(native, 'Resources', 'Yap.entitlements')

// `--product yap-helper` skips the CLI/test products, so app rebuilds compile only what ships.
const buildArgs = ['build', '-c', 'release', '--arch', 'arm64', '--product', 'yap-helper', '--scratch-path', scratch]
const build = spawnSync('swift', buildArgs, { cwd: native, stdio: 'inherit' })
if (build.error?.code === 'ENOENT') {
  console.error('yap: `swift` was not found. Install the Xcode Command Line Tools: xcode-select --install')
  process.exit(1)
}
if (build.status !== 0) process.exit(build.status ?? 1)
const binDir = execFileSync('swift', [...buildArgs, '--show-bin-path'], { cwd: native, encoding: 'utf8' }).trim()

// The on-device MLX language model helper (`native/mlx-llm` -> `yap-mlx`) is a separate package built
// with xcodebuild (MLX needs its Metal shaders compiled into a metallib). It is cached by a hash of its
// sources, so editing Yap itself never recompiles mlx-c / mlx-swift-lm.
const mlxPackage = path.join(native, 'mlx-llm')
const mlxCache = path.join(homedir(), 'Library', 'Caches', 'yap', 'mlx-build')
const mlxProducts = path.join(mlxCache, 'products')

function mlxSourceHash() {
  const hash = createHash('sha256')
  const walk = (relative) => {
    const absolute = path.join(mlxPackage, relative)
    const stat = statSync(absolute, { throwIfNoEntry: false })
    if (!stat) return
    if (stat.isDirectory()) {
      for (const entry of readdirSync(absolute).sort()) walk(path.join(relative, entry))
      return
    }
    hash.update(relative)
    hash.update(readFileSync(absolute))
  }
  for (const input of ['Package.swift', 'Package.resolved', 'Sources']) walk(input)
  return hash.digest('hex')
}

/** Returns the products dir holding `yap-mlx` + its resources, or null when unavailable. */
function buildMLXHelper() {
  if (skipMLX || !existsSync(path.join(mlxPackage, 'Package.swift'))) return null
  const stamp = path.join(mlxProducts, '.source-hash')
  const want = mlxSourceHash()
  const productFiles = ['yap-mlx', 'mlx.metallib', 'mlx-swift_Cmlx.bundle', 'swift-transformers_Hub.bundle']
  const cached =
    existsSync(stamp) &&
    readFileSync(stamp, 'utf8').trim() === want &&
    productFiles.every((name) => existsSync(path.join(mlxProducts, name)))
  if (cached) {
    console.log('yap: MLX helper unchanged; reusing cached yap-mlx')
    return mlxProducts
  }
  console.log('yap: building the MLX helper (yap-mlx) with xcodebuild…')
  const derived = path.join(mlxCache, 'DerivedData')
  const result = spawnSync(
    'xcodebuild',
    [
      '-scheme', 'yap-mlx',
      '-configuration', 'Release',
      '-destination', 'platform=macOS,arch=arm64',
      '-derivedDataPath', derived,
      '-skipMacroValidation',
      '-skipPackagePluginValidation',
      '-quiet',
      'build',
    ],
    { cwd: mlxPackage, stdio: 'inherit' },
  )
  const release = path.join(derived, 'Build', 'Products', 'Release')
  const metallib = path.join(release, 'mlx-swift_Cmlx.bundle', 'Contents', 'Resources', 'default.metallib')
  if (result.error || result.status !== 0 || !existsSync(path.join(release, 'yap-mlx')) || !existsSync(metallib)) {
    const why = result.error?.code === 'ENOENT' ? '`xcodebuild` was not found (install Xcode)' : 'xcodebuild failed'
    const hint = 'If it mentions the Metal Toolchain, run: xcodebuild -downloadComponent MetalToolchain'
    if (requireMLX) {
      console.error(`yap: ${why} building yap-mlx (required for this build). ${hint}`)
      process.exit(1)
    }
    console.warn(`yap: ${why} building yap-mlx; Yap will use llama-server for local AI instead. ${hint}`)
    return null
  }
  rmSync(mlxProducts, { recursive: true, force: true })
  mkdirSync(mlxProducts, { recursive: true })
  cpSync(path.join(release, 'yap-mlx'), path.join(mlxProducts, 'yap-mlx'))
  chmodSync(path.join(mlxProducts, 'yap-mlx'), 0o755)
  spawnSync('strip', [path.join(mlxProducts, 'yap-mlx')], { encoding: 'utf8' })
  // Beside the binary for dev runs (MLX's first lookup); the bundles are what Yap.app ships.
  cpSync(metallib, path.join(mlxProducts, 'mlx.metallib'))
  for (const bundle of ['mlx-swift_Cmlx.bundle', 'swift-transformers_Hub.bundle']) {
    cpSync(path.join(release, bundle), path.join(mlxProducts, bundle), { recursive: true })
  }
  writeFileSync(stamp, want + '\n')
  return mlxProducts
}
const mlxHelper = buildMLXHelper()

rmSync(staging, { recursive: true, force: true })
const contents = path.join(app, 'Contents')
mkdirSync(path.join(contents, 'MacOS'), { recursive: true })
mkdirSync(path.join(contents, 'Resources'), { recursive: true })

// Regenerate with `swift scripts/make-icon.swift`.
cpSync(path.join(root, 'CHANGELOG.md'), path.join(contents, 'Resources', 'CHANGELOG.md'))
cpSync(path.join(native, 'Resources', 'AppIcon.icns'), path.join(contents, 'Resources', 'AppIcon.icns'))
for (const name of ['caramel-voice.py', 'install-caramel.sh']) {
  cpSync(path.join(root, 'scripts', name), path.join(contents, 'Resources', name))
}
const multilingualWorker = path.join(root, 'scripts', 'meeting-multilingual-asr.py')
if (existsSync(multilingualWorker)) {
  cpSync(multilingualWorker, path.join(contents, 'Resources', 'meeting-multilingual-asr.py'))
}

// Bundle the trained 65M int8 Core ML neural formatter inside Yap.app when present so fresh
// DMG installs ship with full neural formatting out of the box (no external download required).
const cachedFormatter = path.join(homedir(), 'Library', 'Application Support', 'FluidAudio', 'Models', 'yap-formatter-65m-coreml')
const hasFormatter = existsSync(path.join(cachedFormatter, 'YapFormatter.mlmodelc')) && existsSync(path.join(cachedFormatter, 'vocab.txt'))
if (hasFormatter) {
  cpSync(cachedFormatter, path.join(contents, 'Resources', 'yap-formatter-65m-coreml'), { recursive: true })
} else if (requireModels) {
  console.error(`yap: YAP_REQUIRE_MODELS is set, but missing ${cachedFormatter}`)
  rmSync(staging, { recursive: true, force: true })
  process.exit(1)
}

// Bundle the trained 22M int8 Core ML uncued sentence self-repair classifier when present.
const cachedRepairer = path.join(homedir(), 'Library', 'Application Support', 'FluidAudio', 'Models', 'yap-repair-22m-coreml')
const hasRepairer = existsSync(path.join(cachedRepairer, 'YapRepair.mlmodelc')) && existsSync(path.join(cachedRepairer, 'vocab.txt'))
if (hasRepairer) {
  cpSync(cachedRepairer, path.join(contents, 'Resources', 'yap-repair-22m-coreml'), { recursive: true })
} else if (requireModels) {
  console.error(`yap: YAP_REQUIRE_MODELS is set, but missing ${cachedRepairer}`)
  rmSync(staging, { recursive: true, force: true })
  process.exit(1)
}

// Bundle the open-source Apache-2.0 CED-Tiny Core ML audio event tagger (AudioSet-527, ~11 MB FP16)
// when present so meetings automatically tag non-speech background & reaction sounds out of the box.
const cachedSoundTagger = path.join(homedir(), 'Library', 'Application Support', 'FluidAudio', 'Models', 'yap-sound-tagger-coreml')
const hasSoundTagger =
  existsSync(path.join(cachedSoundTagger, 'YapSoundTagger.mlmodelc')) && existsSync(path.join(cachedSoundTagger, 'labels.json'))
if (hasSoundTagger) {
  cpSync(cachedSoundTagger, path.join(contents, 'Resources', 'yap-sound-tagger-coreml'), { recursive: true })
} else if (requireModels) {
  console.error(`yap: YAP_REQUIRE_MODELS is set, but missing ${cachedSoundTagger}`)
  rmSync(staging, { recursive: true, force: true })
  process.exit(1)
}

// FluidAudio's resource bundle is deliberately left out: it only holds a text-to-speech
// lexicon, which dictation never loads.
const executable = path.join(contents, 'MacOS', EXECUTABLE)
cpSync(path.join(binDir, 'yap-helper'), executable)
chmodSync(executable, 0o755)
// Strip local/debug symbols from the release executable (~8 MB smaller on disk).
spawnSync('strip', [executable], { encoding: 'utf8' })

// yap-mlx sits beside Yap in Contents/MacOS. Its Metal library ships in the standard SwiftPM resource
// bundle under Contents/Resources (MLX finds it through the app's main bundle): a bare mlx.metallib in
// Contents/MacOS is unsigned non-code there, which fails `codesign --verify --strict` and notarization.
const mlxExecutable = path.join(contents, 'MacOS', 'yap-mlx')
if (mlxHelper) {
  cpSync(path.join(mlxHelper, 'yap-mlx'), mlxExecutable)
  chmodSync(mlxExecutable, 0o755)
  for (const bundle of ['mlx-swift_Cmlx.bundle', 'swift-transformers_Hub.bundle']) {
    cpSync(path.join(mlxHelper, bundle), path.join(contents, 'Resources', bundle), { recursive: true })
  }
}

writeFileSync(
  path.join(contents, 'Info.plist'),
  `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>Yap</string>
  <key>CFBundleDisplayName</key><string>Yap</string>
  <key>CFBundleExecutable</key><string>${EXECUTABLE}</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version}</string>
  <key>CFBundleVersion</key><string>${version}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Yap records while you hold the dictation hotkey and transcribes the audio on this Mac.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Yap adds selected meeting tasks to your default list. If enabled, Yap automatically adds your tasks and reads and updates completion for linked reminders. Your account may sync this list.</string>
  <key>NSCalendarsWriteOnlyAccessUsageDescription</key><string>Yap adds a meeting's scheduled events to Calendar when you click Add to Calendar. Yap can only add events, it cannot read your calendar.</string>
  <key>NSRemindersUsageDescription</key><string>Yap adds selected meeting tasks to your default list. If enabled, Yap automatically adds your tasks and reads and updates completion for linked reminders. Your account may sync this list.</string>
  <key>NSAudioCaptureUsageDescription</key><string>Yap captures system meeting audio alongside your microphone to separate you from remote speakers on this Mac.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Yap captures a single window or screen image only when Pilot Look at pictures is enabled and a command needs to see the screen. Images are never saved to disk.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Yap uses on-device speech recognition as a fallback when needed.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Yap finds your other Macs running Yap nearby so you can sync Voice IDs and record one meeting with several microphones, end-to-end encrypted, and syncs with Yap on your paired iPhone. Everything stays on your local network.</string>
  <key>NSBonjourServices</key><array><string>_yap-meeting._tcp</string><string>_yap-sync._tcp</string></array>
</dict>
</plist>
`,
)

// A real signing identity keeps Microphone and Accessibility grants across rebuilds.
// Prefer Developer ID Application (supports Hardened Runtime + timestamp), then Apple Development,
// then ad-hoc.
function signingIdentity() {
  if (process.env.YAP_CODESIGN_IDENTITY) return process.env.YAP_CODESIGN_IDENTITY
  const found = spawnSync('security', ['find-identity', '-v', '-p', 'codesigning'], { encoding: 'utf8' })
  const names = [...(found.stdout ?? '').matchAll(/"([^"]+)"/g)].map((match) => match[1])
  return (
    names.find((name) => name.startsWith('Developer ID Application')) ??
    names.find((name) => name.startsWith('Apple Development')) ??
    '-'
  )
}

function sign(identity) {
  const isDeveloperID = identity.startsWith('Developer ID Application')
  // Inside-out: the nested helper first (Hardened Runtime + timestamp, no entitlements needed), then the app.
  if (existsSync(mlxExecutable)) {
    const helperArgs = ['--force', '--sign', identity, '--identifier', `${BUNDLE_ID}.mlx`]
    if (identity !== '-') {
      helperArgs.push('--options', 'runtime')
      if (isDeveloperID) helperArgs.push('--timestamp')
    }
    helperArgs.push(mlxExecutable)
    const helper = spawnSync('codesign', helperArgs, { encoding: 'utf8', timeout: 60_000 })
    if (helper.status !== 0) return helper
  }
  const signArgs = ['--force', '--sign', identity, '--identifier', BUNDLE_ID]
  if (identity !== '-') {
    signArgs.push('--options', 'runtime')
    if (existsSync(entitlements)) signArgs.push('--entitlements', entitlements)
    if (isDeveloperID) signArgs.push('--timestamp')
  }
  signArgs.push(app)
  return spawnSync('codesign', signArgs, {
    encoding: 'utf8',
    timeout: 60_000,
  })
}

let identity = signingIdentity()
if (requireSigning && identity === '-') {
  console.error('yap: YAP_REQUIRE_SIGNING is set, but no Apple signing identity was found in the keychain.')
  rmSync(staging, { recursive: true, force: true })
  process.exit(1)
}
let signed = sign(identity)
if (signed.status !== 0 && identity !== '-') {
  if (requireSigning) {
    console.error(`yap: signing with "${identity}" failed (YAP_REQUIRE_SIGNING is set):`)
    console.error((signed.stderr ?? '').trim())
    rmSync(staging, { recursive: true, force: true })
    process.exit(1)
  }
  console.warn(`yap: signing with "${identity}" failed; falling back to an ad-hoc signature.`)
  console.warn((signed.stderr ?? '').trim())
  identity = '-'
  signed = sign(identity)
}
if (signed.status !== 0) {
  console.error((signed.stderr ?? '').trim())
  rmSync(staging, { recursive: true, force: true })
  process.exit(1)
}

const verify = spawnSync('codesign', ['--verify', '--deep', '--strict', app], { encoding: 'utf8' })
if (verify.status !== 0) {
  console.error('yap: codesign verification failed:')
  console.error((verify.stderr ?? '').trim())
  rmSync(staging, { recursive: true, force: true })
  process.exit(1)
}

mkdirSync(outDir, { recursive: true })
const backup = path.join(outDir, `.Yap.previous-${process.pid}`)
const siblingStage = path.join(outDir, `.Yap.staging-${process.pid}`)
rmSync(backup, { recursive: true, force: true })
rmSync(siblingStage, { recursive: true, force: true })
try {
  // Stage beside `target` before moving the existing app aside so a cross-volume copy failure
  // never leaves `target` half-copied or unrecoverable.
  let readyApp = app
  try {
    renameSync(app, siblingStage)
    readyApp = siblingStage
  } catch (err) {
    if (err.code !== 'EXDEV') throw err
    cpSync(app, siblingStage, { recursive: true, preserveTimestamps: true })
    readyApp = siblingStage
  }
  if (existsSync(target)) renameSync(target, backup)
  renameSync(readyApp, target)
  rmSync(backup, { recursive: true, force: true })
} catch (err) {
  rmSync(siblingStage, { recursive: true, force: true })
  if (!existsSync(target) && existsSync(backup)) renameSync(backup, target)
  throw err
} finally {
  rmSync(staging, { recursive: true, force: true })
}

if (installMode || path.resolve(target) === '/Applications/Yap.app') {
  mkdirSync(support, { recursive: true })
  writeFileSync(
    path.join(support, 'build.json'),
    JSON.stringify({ source: sourceHash(), version, bundleId: BUNDLE_ID, appPath: path.resolve(target) }, null, 2) + '\n',
  )
}

console.log(`Built ${target.replace(homedir(), '~')} (signed: ${identity === '-' ? 'ad-hoc' : identity})`)
