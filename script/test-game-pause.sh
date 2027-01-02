#!/bin/bash
set -euo pipefail
# All targets are generated fixtures with a fresh bundle identifier, never real user applications.
cd "$(dirname "$0")/.."
mkdir -p "$HOME/Applications"
tmp="$(mktemp -d "$HOME/Applications/MacSenseTest.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
base=$tmp/Fixture.app
mkdir -p "$base/Contents/MacOS"
bundle="local.macsense.qa.$(uuidgen)"
cat > "$base/Contents/Info.plist" <<PLIST
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>$bundle</string><key>CFBundleExecutable</key><string>Demo</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleName</key><string>Fixture</string></dict></plist>
PLIST
cat > "$tmp/demo.swift" <<'SWIFT'
import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.regular)
DispatchQueue.main.asyncAfter(deadline:.now()+45){ NSApp.terminate(nil) }
app.run()
SWIFT
sdk="${MACSENSE_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
if [[ ! -d "$sdk" ]];then sdk="$(xcrun --sdk macosx --show-sdk-path)";fi
xcrun swiftc -sdk "$sdk" "$tmp/demo.swift" -o "$base/Contents/MacOS/Demo"
cp -R "$base" "$tmp/Trigger.app"
plutil -replace CFBundleIdentifier -string "$bundle.trigger" "$tmp/Trigger.app/Contents/Info.plist"
codesign -s - "$tmp/Trigger.app"
echo '#include <unistd.h>
int main(){sleep(40);return 0;}' | xcrun clang -x c - -o "$base/Contents/MacOS/Worker"
codesign -s - "$base"
sed '/^struct GamingBar/,$d' Sources/Gaming.swift > "$tmp/check.swift"
# Limit auto selection to the freshly generated bundle, including for every repeated pass.
sed "s|func pause(_ task: PauseIdentity) -> Bool {|func pause(_ task: PauseIdentity) -> Bool { guard task.executable.hasPrefix(\"$base/Contents/\") else{return false};|;s/candidates.contains(target.bundle.lowercased())/(target.bundle == \"$bundle\")/" Sources/GamePause.swift > "$tmp/Scoped.swift"
grep -Fq "target.bundle == \"$bundle\"" "$tmp/Scoped.swift"
grep -Fq "guard task.executable.hasPrefix(\"$base/Contents/\")" "$tmp/Scoped.swift"
cat >> "$tmp/check.swift" <<'SWIFT'
let testing=false
struct LabFailure:Error {init(_ message:String){}}
struct Stat {let id:Int,ownerURL:URL?,name:String,memory:Int64,cpu:Double}
enum ProcessSample {static func read()->[Stat]{[]}}
func memInUse()->Double? {nil}
func num(_ n:Double,_ digits:Int)->String { String(n) }
enum InstalledProgram {
static func identifier(_ url:URL)->String? { NSDictionary(contentsOf:url.appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"] as? String }
}
enum Page {case overview}
struct Noop {func pause(){};func clearInterval(){};func resume(){};func stop(){}}
@MainActor class Hub { var tracker=Noop(),power=Noop(),watch=Noop(),skipInterval=false,page=Page.overview;func schedule(){};func update(){} }
@MainActor class MacSenseApp {static var instance:MacSenseApp?;func refreshStatus(){};func show(){}}
@main struct Check {
@MainActor static func main() async throws {
if CommandLine.arguments[1]=="--game-rescue" {PauseRescue.run();return}
UserDefaults.standard.removeObject(forKey:"gaming.pause.plan.v2")
let hub=Hub(), mode=GameSession()
let url=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let id=CommandLine.arguments[2]
guard id.hasPrefix("local.macsense.qa."),InstalledProgram.identifier(url)==id else {exit(1)}
if CommandLine.arguments.count==4 {
guard let pid=pid_t(CommandLine.arguments[3]),let (identity,_)=PauseIdentity.read(pid),identity.executable==url.path+"/Contents/MacOS/Demo" else{exit(10)}
let session=PauseKeeper()
try session.start{}
guard session.pause(identity) else{exit(11)}
usleep(150000)
guard identity.state==4 else{exit(12)}
_exit(0)
}
let options=NSWorkspace.OpenConfiguration()
options.activates=false
let first=try await NSWorkspace.shared.openApplication(at:url,configuration:options)
try await Task.sleep(for:.seconds(1))
guard let row=GameSession.current().first(where:{$0.target.bundle==id && $0.target.path==url.path && $0.pid == first.processIdentifier}) else {print("fixture missing");exit(2)}
print("fixture allowed",row.allowed,row.reason ?? "")
guard row.allowed else {first.terminate();exit(3)}
guard let (identity,_)=PauseIdentity.read(row.pid) else{exit(4)}
defer{_=identity.resume();first.terminate()}
let autoWorker=Process()
autoWorker.executableURL=url.appendingPathComponent("Contents/MacOS/Worker")
try autoWorker.run()
defer{autoWorker.terminate()}
mode.toggle(hub)
guard mode.active,!mode.showing,mode.autoSession else{throw LabFailure("one click")}
print("PASS one click with no saved list")
try await Task.sleep(for:.milliseconds(800))
print("pause",mode.message,mode.stopped,identity.state as Any)
guard mode.stopped==[row.pid,autoWorker.processIdentifier],PauseIdentity.read(autoWorker.processIdentifier)?.1==4,identity.state==4 else{throw LabFailure("pause")}
mode.toggle(hub)
try await Task.sleep(for:.milliseconds(300))
guard let status=identity.state,status != 4 else{throw LabFailure("resume")}
guard let resumedWorker=PauseIdentity.read(autoWorker.processIdentifier),resumedWorker.1 != 4 else {throw LabFailure("worker resume")}
autoWorker.terminate()
print("PASS same identity and worker resumed")
let orphan=Process()
orphan.executableURL=Bundle.main.executableURL
orphan.arguments=[url.path,id,String(row.pid)]
try orphan.run()
orphan.waitUntilExit()
try await Task.sleep(for:.milliseconds(450))
guard orphan.terminationStatus==0,let live=identity.state,live != 4 else{throw LabFailure("guard")}
print("PASS crash resumed")
let trigger=url.deletingLastPathComponent().appendingPathComponent("Trigger.app")
let helper=url.appendingPathComponent("Contents/MacOS/Worker")
let worker=Process()
worker.executableURL=helper
mode.save(PausePlan(helpers:[helper.path:row.target],game:GameTarget(path:trigger.path,bundle:id+".trigger",name:"Fixture")))
mode.attach(hub)
let game=try await NSWorkspace.shared.openApplication(at:trigger,configuration:options)
defer{game.terminate()}
try await Task.sleep(for:.milliseconds(800))
print("trigger",mode.active)
guard mode.active else{throw LabFailure("auto launch")}
try worker.run()
defer{worker.terminate()}
try await Task.sleep(for:.seconds(11))
guard let (workerID,st)=PauseIdentity.read(worker.processIdentifier) else {throw LabFailure("worker")}
defer{_=workerID.resume()}
guard st==4,mode.stopped==[workerID.pid],identity.state != 4 else{throw LabFailure("helper")}
print("PASS auto launch, delayed worker stopped alone")
game.terminate()
try await Task.sleep(for:.seconds(2))
guard !mode.active,let resumed=workerID.state,resumed != 4 else{throw LabFailure("auto end")}
print("PASS auto stop on game exit")
UserDefaults.standard.removeObject(forKey:"gaming.pause.plan.v2")
}
}
SWIFT
xcrun swiftc -parse-as-library -swift-version 6 -sdk "$sdk" "$tmp/Scoped.swift" "$tmp/check.swift" -o "$tmp/GamingFixture"
"$tmp/GamingFixture" "$base" "$bundle"
