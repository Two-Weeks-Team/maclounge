# Disk Space in MacLounge

Open **Inspect Disk Space…** in the Mac app or menu bar. No iPhone, registration or storage sharing is required. Disk Space starts in English. Use the sliders button in the top toolbar, then **Language**, to switch to Korean. The window remembers your choice.

**처음 사용하기** · **Inspect Disk Space…**에서 상단 슬라이더 버튼 → **Language → Korean**을 선택합니다. **폴더 선택** 후 오른쪽에서 검사 방식을 고르고 **검사 시작**을 누릅니다. 중복 묶음의 **Finder에서 보기**로 실제 위치를 확인할 수 있습니다. 검사 결과와 경로는 iPhone으로 전송되지 않습니다.

Live scans require [Python 3.14](https://www.python.org/downloads/macos/) from python.org or Homebrew (`brew install python@3.14`). MacLounge checks the resolved installation and its parent directories before launching Python. Install it under your own account or through the system installer. Installations owned by another regular account, open to writes by ordinary groups or everyone, or using additional access control entries are skipped.

If **Set up live inspections** appears, follow **View macOS installers on python.org**. Select the newest release in the **3.14** series. The latest Python release overall may be a different version. After installation, select **Retry inspection** to keep your folder and options. **Explore a sample** opens example data without inspecting your files.

## Choose a scope

On the internal disk, the file count updates every 10,000 files. It counts files checked so far. The final report lists skipped entries separately.

- **Explore a sample** and **Open saved report** work without Python. MacLounge checks the standard framework and Apple Silicon and Intel Homebrew locations on each scan, including compression support when needed.
- **Inspect internal disk** reads metadata on the Data volume. The preset skips other home directories under Users, personal folders, known Apple media caches and some app libraries. If macOS asks for media access, choose **Don’t Allow**. The scan can continue without it. Review **Partial scan** for exclusions. Start a new baseline after updating because these exclusions change what gets counted. Cancel or close the window to discard a scan.
- **Choose a folder** starts with metadata only. Optional developer inspection also reads Git HEAD and worktree references to report tool and repository indicators. It cannot determine whether jobs are active. Duplicate comparison reads eligible files directly inside the folder. Choose local, unsynced data on the internal disk. Estimates leave originals intact and create no archive. Content inventories are limited to 250,000 files. For a larger tree, select a smaller folder.

Both compression estimates read eligible files up to 16 MiB each. They skip a folder and its contents when it contains a `.git` entry. Protected locations such as `Library` and `workspaces` are also excluded.

- **Log estimate** checks only `.log` files directly in the chosen folder last modified at least 90 days ago.
- **Document estimate** includes subfolders and checks `.md`, `.rst`, `.py`, `.js`, `.jsx`, `.ts`, `.tsx` and `.css` files last modified at least 30 days ago. A folder containing only `.txt` or `.pdf` files will show zero files analyzed.
- **Compare downloads** checks identical content. **Show in Finder** selects matching paths from a live comparison. Files can change after inspection. **Cleanup tools → Review download copies** requires picking the keeper and one other file directly in Downloads. Check sync and app references yourself. The tool rechecks identity, attributes and bytes before moving one confirmed copy to Trash. It never empties Trash. To restore, drag the file from Trash to Downloads.
- **Cleanup tools → Clean test builds** looks for identical binaries matching Disk Space test patterns in private temporary test directories. A match cannot prove origin. Check both paths before confirming. Only an older copy goes to Trash. The newer copy is temporary too. MacLounge never permanently deletes a file through either cleanup tool. Wait for the result before closing the window. MacLounge first isolates the file under its original name in a unique MacLounge Recovery folder beside it. A new save at the original path stays in place. On interruption or an unverified move, check that folder, the original path and Trash before retrying. To recover, drag the file back without replacing a newer file.

After selecting two files, MacLounge allows a short interval for Finder access attributes to settle. The contents, permissions and extended attributes must match. Modification dates may differ. Compare the dates shown before choosing which copy to keep. Returning from review preserves your inspection until a move is attempted. Run the inspection again after moving a file.

## Reports and maintenance

In inspection settings choose **Save inspection report…** after a live scan. The JSON (up to 8 MB) contains aggregate measurements and a scope identifier. The local Finder list is separate and is discarded when you change the inspection or close the window. Treat saved reports as private. Only share them deliberately. Opening a saved report or sample enables no file actions. iPhone storage sharing remains independent.

The Mac-only Swift package target `Sources/MacFreeSpace` incorporates [ComBba/MacFreeSpace at 64a875c](https://github.com/ComBba/MacFreeSpace/tree/64a875c5f9fbc6eea5f834d961023b0132449e2e). MacLounge builds it from tracked source, without a separate app, checkout or runtime download.

To update, compare the pinned revision with the proposed upstream commit. The Swift files except `DiskSpaceWindow.swift` and `TrashMove.swift` come from `Desktop/`. The Engine directory holds `Desktop/example.json` and the seven root Python modules listed in upstream `Desktop/build.sh`. Preserve local changes to Dashboard, Inspector, BuildCopy, BuildReview, DuplicateReview, Report, report.py, archive_review.py, disk_audit.py, developer_audit.py and duplicates.py. Review the new revision and update the pin in the same PR. Standalone rendering, release tooling and separate experimental archive utilities stay upstream.

Run `swift test`, regenerate with `xcodegen generate` and build MacLoungeMac. Check both entry points and live scans from the built app. For the original engine suite, copy upstream's test files and auxiliary modules to a private scratch checkout and overlay the packaged Python modules before running `python3.14 -B -m unittest discover`. Exercise cleanup with disposable fixtures only.

## Early warning and jobs that need space

The Mac judges free space on the home folder's volume every second, whether or not an iPhone is connected or a model is running. Besides the alert level in Settings (15 GB held for two minutes by default), it looks at the share of the disk that is free: 15 % or less is a note, 10 % held for two minutes is running low, 5 % confirmed by two readings in a row is a warning, and 2 % is critical at once. A forecast from the last hour and day raises a warning when the disk runs out within 24 hours; it is given only when readings are dense and steady, never from two readings. The menu shows the stage, what is free and why. Each stage is announced once per stretch of low space, and a stage that came from the share comes down only after free space has stayed one point above its line for two minutes.

Builds and tests can check before they start whether they should fit:

```sh
swift build --product maclounge-job
maclounge-job check --project maclounge --tool xcodebuild --version 26 --os macOS --model MacLoungeMac
maclounge-job run   --project maclounge --tool xcodebuild --need 15GB -- xcodebuild ... build
```

### Test results and recordings

Disk Space → Cleanup tools → Test results and recordings reads a folder you choose (not its subfolders) and groups
files that share a name into runs: `name.xcresult`, `name.mov`/`.mp4`, `name.log`/`.txt` and a recorder's
`name.recpid`. `xcresulttool` says whether each run passed and which tests on which device it held. These stay, with
the reason shown: a run still recording (its recorder process is alive), a failed run, a run whose result is missing
or unreadable, a run another text file in the folder (or one level down) names by any path other than the run's own files, every
run while any such text file cannot be read through, the newest passing run of each test on each device, the newest
recording or log of a test and device when that newest pass has none, a file that is not what its name says (a
folder named .mov, a result without Info.plist), anything changed in the last ten minutes, and anything that shares
a file through a hard or symbolic link. Only an older passing run can go: the folder is read again right before,
each file is checked again just before it moves and again where it lands, and all its files go to the Trash or none
do. One approval moves once, recorded in `SpentResultApprovals.json` (or `MACLOUNGE_RESULT_APPROVALS`), also after
a restore or a relaunch. The receipt lists each file's place in the Trash, its allocated size and free space before
and after (nothing is freed until the Trash is emptied). "Put back" returns a file only if it is still the file that
moved and its place is free; any that cannot go back stay listed with where they are and why, with "Try putting back
again".

### Build caches

Disk Space → Cleanup tools → Build caches reads a folder you choose (four levels down, not following links or
entering `.git`, `node_modules`, virtual environments or results) and lists only caches a tool marks as its own:
Cargo's `target` (CACHEDIR.TAG with Cargo's signature and `.rustc_info.json`; per profile `incremental`, `deps`,
`build`), SwiftPM's `.build` (`workspace-state.json`; intermediates, index and module/Clang caches in either layout,
and downloaded packages) and Xcode's DerivedData folders (`info.plist` naming the workspace;
`Build/Intermediates.noindex`, `Index.noindex`, `ModuleCache.noindex`, `SourcePackages`). Products, executables,
`.fingerprint`, `Logs` (results) and sources are never listed. A cache stays when something in it changed in the
last ten minutes, a process has a file in it open (`lsof +D`), a build tool (`ps` program name) works in its project
or names it, either check gives no answer, or it shares files through links: Cargo's `deps` holds hard links to the
built program, so it stays. A cache is not listed when any folder on its way, its own folders or the files that name
its tool are links or lie outside the chosen folder, and this is checked again before each folder moves. A downloaded
package stays unless git shows its checkout with no changes, untracked or ignored files and no stash, and every commit
its HEAD, branches and tags name held by a remote branch (a local tag alone proves nothing); a cache with test results
inside stays. When the record of moved caches cannot be written nothing moves, and a record that fails after the move
puts the folders back. A cache moves to the Trash after the folder is read again, each part checked just before
it moves and where it lands, all of it or none, once per approval; the receipt keeps what was planned and what moved,
and "Put back" returns it. Moved folders are recorded in `BuildCaches.json` (or `MACLOUNGE_CACHE_LEDGER`): a cache the
tool made again is marked as such and each folder counts once toward what was moved.

From the iPhone, the cat offers one such cache, only in a folder whose project you let the Mac read (its Orca
registration and remote the same as at the first read), and the Mac asks Orca again just before it moves anything or
puts anything back. After a move, the result shows each folder as the Mac's record has it now, and **Put Back** asks for
one folder at a time on that look; the Mac checks the receipt, the project and the place again, puts it back once, and a
newer look ends the request. When sharing stops before the Mac said what happened, the answer is no longer sent and the
result stays not known until the record is read. A second, permanent choice for a moved item is not offered: the
receipt holds no proof of the volume it moved on.

### Virtual machine disks

Disk Space → Cleanup tools → Virtual machine disks reads, and only reads, the disks each tool keeps in its own place:
Docker Desktop's `Docker.raw` where its settings' `DataFolder` puts it, Tart's `~/.tart/vms/*/disk.img`, Lima's and
Colima's `diffdisk` (or `disk` beside the machine's own `lima.yaml`) and UTM's bundles, every folder on the way a real folder in the home folder. Disk images of 1 GB or
more found in a folder you choose are measured with their owner unknown, whatever their name. Each shows the size the
guest sees and what the Mac holds. The app never changes or moves a disk file and never starts, stops or cleans a
guest: cleaning inside a guest cannot be undone from here, so it only lists the steps (for Docker, only the build cache
with `docker builder prune`), and only once **Record before** read the guest well enough to compare afterwards.
**Record before** and **Measure after** read which programs hold the disk open: the machine counts as on only when the
owning tool's process (for Virtualization-framework machines, Apple's Virtualization service) holds its own disk, and
as off when nothing does; a disk also held by anything else (qemu-img, rsync) leaves power unknown. Docker is asked for
its image and container IDs and `docker system df` only about Docker Desktop's own disk for the person using the Mac,
while it is on, its socket `~/.docker/run/docker.sock` is theirs, and the Docker CLI's context names exactly that
socket; every command, and the `docker builder prune` step shown, carries `-H unix://…/docker.sock` so a context
changed meanwhile cannot send it elsewhere. A disk file replaced after it was chosen is not compared: find it again. The result is **kept** only when the same
Docker disk was on both times with the same images and containers; anything seen to differ is **changed**, and a closed
Docker, an unknown owner, a guest that cannot be listed or a Docker that did not answer stay **unknown**, with a warning
in place of the cleanup steps. Size and free space changes are shown only for the same disk on the same volume; other
work on the volume also moves free space.

### Lossless compression

Disk Space → Cleanup tools → Lossless compression lists files of 1 MB or more in a folder you choose (without following
links) and keeps those that are open, already compressed, hard-linked, changed in the last ten minutes, carry a resource
fork, cannot be read, share blocks with a clone (APFS's per-file private size is smaller than the allocation, or cannot
be read) or are code whose signature `codesign` cannot check. **Sample** compresses copies of up to five files next to
them (`ditto --hfsCompression --noclone`: on APFS ditto otherwise clones, and a clone is never compressed), measures
them and removes the copies. **Compress all** approves exactly the files the list showed, as they were then, with that
sample; it runs only when the sample came from those files and saved 10% or more, within ten minutes of the list. Each
file must still be the one shown and pass every reason to keep it again; its compressed copy is checked for the same
SHA-256, permissions, owner, modification time, extended attributes and `codesign -v --strict` result and must take less
space; it then takes the file's place in one `renamex_np` swap and is checked again. A mismatch, or a Trash that refuses
the uncompressed file, swaps the original back. The file must still be the same, with one name and not open, right
before the swap, and afterwards each of the two files is checked by inode to be where it belongs. When another app saved
the file at that moment, its new save stays in place (swapped back if needed), nothing goes to the Trash, and the earlier
version, if it survived, is kept and named as such, not to be renamed over the new save. Content written into the original
itself (same inode) is a save too, since nothing but another app writes it; it goes back in place. A change to the
compressed file after the swap cannot be told from a fault: the original goes back and the changed version is kept and
named. A copy is removed only when it is this run's compressed duplicate (inode), still holds exactly the original
content, and the original content is whole at its own path; every other version stays, and the receipt says where each
is and whether to rename it back or take it out under another name.

### Identical models and packages

Disk Space → Cleanup tools → Identical models and packages reads files of 50 MB or more in a folder you choose (four
levels, links not followed) and groups them by size and SHA-256, each file hashed between two identical `lstat`
readings so one that changes while read is left out. The folder's total is shown as listed sizes, not as what the disk
holds. In each group the first readable file stays as it is; another copy is ready only when it has one name, holds all
of its blocks alone (APFS private size equals its allocation), no link in the folder points at it, it is not open, has
not changed in ten minutes, is not a recovery copy (in the Trash, `.bak`, `.orig`, `.backup`, `.maclounge-*`), is on
the same volume and has the same permissions, owner, flags and extended attributes as the copy kept. **Make clones**
approves exactly those copies as shown, for ten minutes, once. Right before each one the app checks both files again,
makes an APFS clone of the kept copy beside it (`clonefile`), gives the clone the copy's own time and permissions,
checks it has the same content, permissions, owner, time and attributes, and swaps it in with `renamex_np`; the
replaced file goes to the Trash, and every version that changed meanwhile is kept and named, as for compression. What can
come back is counted only from the bytes each copy held alone, and only once the Trash is emptied; it is then measured.

### Test simulators

`maclounge-job run` gives the job `MACLOUNGE_SIMULATOR_TAG` and `MACLOUNGE_SIMULATOR_SET` (your own device set, or
the one given with `--simulator-set DIR`). A simulator the job makes in that set with the tag in its name, for example
`xcrun simctl create "UI 18.5 $MACLOUNGE_SIMULATOR_TAG" ...`, is recorded as the job's. Inside a job,
`maclounge-job device --runtime RUNTIME --type DEVICE-TYPE [--name LABEL] [--keep-state]` prints a device to use:
one this job made before (proven, same runtime and type, shut down, not failure evidence, not in use by another run of
it), erased first unless `--keep-state`, or else a new one carrying the run's tag. `Scripts/ui-test.sh` runs one UI
test that way and records the screen only with `--record`, for first-screen and failure reproductions. It never writes
over an earlier output: an existing `OUT.xcresult`, `.log`, `.mov` or `.recpid` stops it (exit 73) before a
device is chosen, as does a missing option (64); after the device is chosen each output is opened without clobbering,
so one another run wrote meanwhile stops it (73) and stays as it is, with or without `--record`. A recorder file or
log is written to or removed only while it is still the very file this run made (same device and inode); one another
run put in its place stays. A recording that does not start stops it before the test, and one
that fails or comes out empty turns a passing test into exit 70; an interruption closes the recording and exits 130.
The device a run was handed is linked to it before it is erased, so a failed or broken-off run keeps that device as
evidence: it is not handed out again or offered for removal, and a retry gets a new one. A newest pass whose
recording or log is empty or malformed does not stand in for an older real one. A device that only appears
while the job runs may be Xcode's own, so it is credited to no one; every device that appears during a failed run is
kept as evidence. The record is
`~/Library/Application Support/org.maclounge.mac/Simulators.json` (or `MACLOUNGE_SIMULATOR_LEDGER`).

Disk Space → Cleanup tools → Test simulators lists every device. Only a device a job is proven to have made (its tag,
in the same set), claimed by that one job, shut down, not failure evidence, unused for 24 hours and with no running
job claiming it is offered; the rest show why they stay. Older records without a tag prove nothing.
Removing a simulator cannot be undone, so MacLounge never runs it: after checking the device again it shows the
`xcrun simctl delete` command (and how to make an empty one like it), valid for ten minutes and that device only.
Once you have run it, "Measure again" reads the list and free space again; the change is shown as measured, which can
include other work on the Mac.


`check` compares the largest use of the last ten finished runs under the same conditions, or a stated `--need`, plus a 10 GB reserve and what jobs already running still expect, with what is free. It exits 0 when the job should fit, 3 when it may not, 4 when nothing is known (no successful past run and no stated need, or another job running with nothing known about it), and 5 when the jobs file cannot be read, which it leaves unchanged. Failed runs are kept but do not set the expected need on their own. `run` starts the command only on 0, or with `--force`, records free space when it started, the lowest it saw (one reading a second, so a shorter dip can be missed), and when it ended, and exits with the command's own code. A job already running is never stopped. Records go to `MACLOUNGE_JOB_LEDGER` when set, or to `StorageJobs.json` next to the Mac app's files; the Mac app reads them and counts what running jobs still expect as a reason to warn.

