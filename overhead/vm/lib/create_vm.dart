/// Creates the SPOT Linux and Windows VMs the e2e suites run on (`e2e.dart`).
///
/// Each gets what building with Bazel needs: a C/C++ toolchain, git, and
/// bazelisk, which reads each workspace's `.bazelversion`. No Dart SDK: the
/// rules fetch theirs. A repository that needs more on its VMs passes a
/// [LinuxVm] or [WindowsVm] with its additions to [createLinuxVm] or
/// [createWindowsVm] from a `dart_binary` of its own; the rest run
/// `@overhead//vm:create_linux_vm` and `@overhead//vm:create_windows_vm`.
///
/// Both return once the VM has finished its startup script, or exit non-zero
/// naming the step it stopped at.
library;

import 'dart:io';

import 'gcloud.dart';

/// How long a VM lives unless `--max-run-duration=` says otherwise.
///
/// GCP itself deletes the VM when it runs out (`--max-run-duration` with
/// `--instance-termination-action=DELETE`), so a VM whose creator, or the
/// agent driving it, dies part way through costs hours rather than days. One
/// left running once cost about 50 hours of an n2-standard-16 Windows VM.
const defaultMaxRunDuration = Duration(hours: 4);

/// The command line both creators take: `[vm-name] [--machine-type=<type>]
/// [--disk-size=<size>] [--max-run-duration=<hours>h]`.
final class CreateArgs {
  CreateArgs(
    this.name,
    this.machineType,
    this.diskSize, [
    this.maxRunDuration = defaultMaxRunDuration,
  ]);

  /// Parses [args], defaulting what they leave out. Throws [FormatException].
  factory CreateArgs.parse(
    List<String> args, {
    required String defaultName,
    required String defaultMachineType,
    required String defaultDiskSize,
  }) {
    final positional = <String>[];
    var machineType = defaultMachineType;
    var diskSize = defaultDiskSize;
    var maxRunDuration = defaultMaxRunDuration;
    for (final arg in args) {
      if (arg.startsWith('--machine-type=')) {
        machineType = arg.substring('--machine-type='.length);
      } else if (arg.startsWith('--disk-size=')) {
        diskSize = arg.substring('--disk-size='.length);
      } else if (arg.startsWith('--max-run-duration=')) {
        maxRunDuration = _hours(arg.substring('--max-run-duration='.length));
      } else if (arg.startsWith('-')) {
        throw FormatException('unknown option $arg');
      } else {
        positional.add(arg);
      }
    }
    if (positional.length > 1) {
      throw FormatException('one VM name, not ${positional.join(' ')}');
    }
    return CreateArgs(
      positional.isEmpty ? defaultName : positional.single,
      machineType,
      diskSize,
      maxRunDuration,
    );
  }

  final String name;
  final String machineType;
  final String diskSize;

  /// When GCP deletes the VM, counted from its start. There is always one: a
  /// longer job asks for a longer limit, never for none.
  final Duration maxRunDuration;
}

/// A whole number of hours, `6h`, as a [Duration] of at least one hour.
Duration _hours(String value) {
  final hours = RegExp(r'^(\d+)h$').firstMatch(value)?[1];
  final n = hours == null ? null : int.parse(hours);
  if (n == null || n < 1) {
    throw FormatException(
      '--max-run-duration=$value: give a whole number of hours, such as '
      '${defaultMaxRunDuration.inHours + 2}h; a VM always has a limit',
    );
  }
  return Duration(hours: n);
}

/// The usage line for a creator called [tool] with [machineType] and
/// [diskSize] as its defaults.
String _usage(String tool, String machineType, String diskSize) =>
    'Usage: $tool [vm-name] [--machine-type=$machineType] '
    '[--disk-size=$diskSize] '
    '[--max-run-duration=${defaultMaxRunDuration.inHours}h]';

/// What a Linux VM is, beyond the defaults.
final class LinuxVm {
  const LinuxVm({
    this.defaultName = 'e2e-linux',
    this.machineType = 'e2-standard-4',
    this.diskSize = '60GB',
    this.aptPackages = const [],
    this.startup = '',
  });

  final String defaultName;

  /// The default machine type; `--machine-type=` overrides it.
  final String machineType;

  /// The default boot disk size; `--disk-size=` overrides it.
  final String diskSize;

  /// Ubuntu packages to install besides the build basics.
  final List<String> aptPackages;

  /// Bash run as root after the basics are installed (`set -e` holds).
  final String startup;
}

/// Ubuntu 24.04, the image GitHub's `ubuntu-latest` runner has, so facts a
/// build resolves from its host match CI's.
const linuxImageFamily = 'ubuntu-2404-lts-amd64';
const _linuxImageProject = 'ubuntu-os-cloud';

/// The Linux startup script for [vm].
String linuxStartupScript(LinuxVm vm) =>
    '''
#!/bin/bash
set -ex
# A failed step leaves its own mark, so the wait stops at once rather than
# running out its deadline.
trap 'echo STARTUP_FAILED > /tmp/startup_complete' ERR

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
# build-essential: the C/C++ toolchain for cc rules. zip, unzip, curl, git,
# python3: what Bazel and repository rules expect of a host.
apt-get install -y -qq build-essential zip unzip curl git python3 ${vm.aptPackages.join(' ')}

# bazelisk, as bazel: it runs the version each workspace's .bazelversion names.
if ! command -v bazel &>/dev/null; then
  curl -fsSL https://github.com/bazelbuild/bazelisk/releases/latest/download/bazelisk-linux-amd64 -o /usr/local/bin/bazel
  chmod +x /usr/local/bin/bazel
fi

${vm.startup}

echo STARTUP_COMPLETE > /tmp/startup_complete
''';

/// Creates the Linux VM [args] describe and waits for its startup script.
Future<void> createLinuxVm(
  List<String> args, {
  LinuxVm vm = const LinuxVm(),
}) async {
  final CreateArgs parsed;
  try {
    parsed = CreateArgs.parse(
      args,
      defaultName: vm.defaultName,
      defaultMachineType: vm.machineType,
      defaultDiskSize: vm.diskSize,
    );
  } on FormatException catch (e) {
    stderr.writeln(
      '${e.message}\n'
      '${_usage('create_linux_vm', vm.machineType, vm.diskSize)}',
    );
    exit(2);
  }
  final name = parsed.name;
  _describe(name, 'Linux', parsed, linuxImageFamily, await zone());

  // From a file: `--metadata` splits its value on commas, and the script has
  // them.
  final tmp = Directory.systemTemp.createTempSync('linux_vm_');
  try {
    final startup = File('${tmp.path}/startup.sh')
      ..writeAsStringSync(linuxStartupScript(vm));
    await gcloud([
      'compute',
      'instances',
      'create',
      name,
      ..._common(parsed, await zone()),
      '--image-family=$linuxImageFamily',
      '--image-project=$_linuxImageProject',
      '--metadata-from-file=startup-script=${startup.path}',
    ]);
  } finally {
    tmp.deleteSync(recursive: true);
  }

  await waitForSsh(name);
  stdout.writeln('Waiting for the startup script ...');
  final deadline = DateTime.now().add(const Duration(minutes: 10));
  while (true) {
    final r = await ssh(name, 'cat /tmp/startup_complete 2>/dev/null');
    final mark = r.stdout.toString();
    if (mark.contains('STARTUP_COMPLETE')) break;
    if (mark.contains('STARTUP_FAILED') || DateTime.now().isAfter(deadline)) {
      stderr.writeln(
        'The startup script did not finish. Its log: gcloud compute ssh '
        "$name --command 'sudo journalctl -u google-startup-scripts'",
      );
      exit(1);
    }
    await Future<void>.delayed(const Duration(seconds: 10));
  }
  _ready(name, parsed);
}

/// What a Windows VM is, beyond the defaults.
final class WindowsVm {
  const WindowsVm({
    this.defaultName = 'e2e-windows',
    this.machineType = 'e2-standard-4',
    this.diskSize = '100GB',
    this.displayDevice = false,
    this.specialize = '',
    this.startup = '',
    this.defenderPaths = const [],
    this.defenderProcesses = const [],
  });

  final String defaultName;

  /// The default machine type; `--machine-type=` overrides it.
  final String machineType;

  /// The default boot disk size; `--disk-size=` overrides it.
  final String diskSize;

  /// Whether the VM has a virtual display device, for D3D rendering and
  /// screen capture.
  final bool displayDevice;

  /// PowerShell run once at first boot, during sysprep, after OpenSSH is
  /// installed: creating users, say.
  final String specialize;

  /// PowerShell run at every boot after the toolchain is installed and before
  /// the VM reports itself ready. It runs under [windowsStep], so it may
  /// call `Step "<what>" { ... }` to name what it is doing in
  /// `C:\startup_progress.txt` and fail the startup when a step fails.
  final String startup;

  /// Directories Defender's real-time scan skips, besides
  /// [windowsDefenderPaths].
  final List<String> defenderPaths;

  /// Processes whose file access Defender skips, besides
  /// [windowsDefenderProcesses].
  final List<String> defenderProcesses;
}

/// Where the e2e runner puts output bases, its disk cache, and checkouts on a
/// Windows VM, and the temporary directories builds write to: none of them
/// is scanned by Defender.
const windowsDefenderPaths = [
  r'C:\b',
  r'C:\bdc',
  r'C:\src',
  r'C:\temp',
  r'C:\Windows\Temp',
];

/// The processes a Bazel build of Dart and C++ runs most.
const windowsDefenderProcesses = [
  'java.exe',
  'bazel.exe',
  'dart.exe',
  'dartaotruntime.exe',
  'cl.exe',
  'link.exe',
];

const _windowsImageFamily = 'windows-2022';
const _windowsImageProject = 'windows-cloud';

/// Marks the Windows startup script leaves: `C:\startup_complete.txt` when it
/// finishes or fails, `C:\startup_progress.txt` with the step it is on.
const windowsStartupMarker = r'C:\startup_complete.txt';
const windowsStartupProgress = r'C:\startup_progress.txt';

/// The PowerShell `Step` function the startup script runs each step under:
/// it records the step in [windowsStartupProgress], and a step that throws or
/// whose last native command exits non-zero (other than 3010 and 1641, which
/// ask for a reboot) writes `STARTUP_FAILED: <step>` to [windowsStartupMarker]
/// and to the serial port, which can be read without SSH, and ends the script.
const windowsStep = r'''
function Step([string]$what, [scriptblock]$body) {
    Set-Content -Path 'C:\startup_progress.txt' -Value "$(Get-Date -Format o) $what"
    $global:LASTEXITCODE = 0
    try { & $body } catch {
        Set-Content -Path 'C:\startup_complete.txt' -Value "STARTUP_FAILED: $what`: $_"
        Write-Host "STARTUP_FAILED: $what`: $_"
        exit 1
    }
    if ($LASTEXITCODE -notin 0, 1641, 3010) {
        Set-Content -Path 'C:\startup_complete.txt' -Value "STARTUP_FAILED: $what (exit $LASTEXITCODE)"
        Write-Host "STARTUP_FAILED: $what (exit $LASTEXITCODE)"
        exit 1
    }
}
''';

/// The Windows sysprep script for [vm]. The `windows-2022` image ships no
/// OpenSSH, and `enable-windows-ssh=TRUE` only configures one already there,
/// so this installs Google's package; it is what makes `gcloud compute ssh`
/// work.
String windowsSpecializeScript(WindowsVm vm) =>
    '''
googet -noconfirm=true install google-compute-engine-ssh
${vm.specialize}
''';

/// OpenSSH for Windows, Git for Windows and bazelisk, which the Windows
/// startup script downloads from their GitHub releases and checks against
/// these digests. Bump them with the multitool tools (docs/CHORES.md).
const windowsOpenSsh = (
  url:
      'https://github.com/PowerShell/Win32-OpenSSH/releases/download/'
      '10.4.0.0p1-Preview/OpenSSH-Win64.zip',
  sha256: 'b67ff8becd203502190ec42ac7787c24c2cd3325ed7700485fe7a1c83d2a7957',
);
const windowsGitInstaller = (
  url:
      'https://github.com/git-for-windows/git/releases/download/'
      'v2.56.1.windows.2/Git-2.56.1.2-64-bit.exe',
  sha256: '4666c08263a3d9e2b2631cc27a4b4b4fac67ce9815470b8fe10219dc09bd8b1f',
);
const windowsBazelisk = (
  url:
      'https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/'
      'bazelisk-windows-amd64.exe',
  sha256: '19ec714cfaae7bffbf9379c4f19cf7f7b22fce7f2573950f6815cb0da977e398',
);

/// The Windows startup script for [vm].
///
/// It installs nothing through Chocolatey: its community feed hung VMs at
/// random (`choco install git` spun 43 minutes of CPU and installed nothing,
/// twice in a dozen VMs). Each tool is downloaded from its publisher with
/// curl, which gives up on a stalled transfer and retries, and is checked:
/// OpenSSH, Git and bazelisk against pinned digests, Microsoft's installers,
/// whose URLs always serve the current release, by their Authenticode signature.
/// Each installer has a time limit, so a hang ends as `STARTUP_FAILED`
/// naming the step rather than as a VM that never becomes ready.
String windowsStartupScript(WindowsVm vm) {
  String quoted(List<String> items) => items.map((i) => "'$i'").join(',');
  return '''
\$ErrorActionPreference = "Stop"
$windowsStep
function Get-Checked([string]\$url, [string]\$out, [string]\$sha256) {
    # Windows' own curl: --speed-limit ends a stalled transfer, which
    # Invoke-WebRequest never does.
    curl.exe -fsSL --retry 5 --connect-timeout 30 --speed-limit 10000 --speed-time 60 --max-time 1200 -o \$out \$url
    if (\$LASTEXITCODE -ne 0) { throw "curl exit \$LASTEXITCODE for \$url" }
    if (\$sha256) {
        \$got = (Get-FileHash \$out -Algorithm SHA256).Hash.ToLower()
        if (\$got -ne \$sha256) { throw "\$url has sha256 \$got, not \$sha256" }
    } else {
        \$sig = Get-AuthenticodeSignature \$out
        if (\$sig.Status -ne 'Valid' -or \$sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
            throw "\$url is not signed by Microsoft: \$(\$sig.Status) \$(\$sig.SignerCertificate.Subject)"
        }
    }
}
function Install-Checked([string]\$exe, [string[]]\$arguments, [int]\$minutes) {
    \$p = Start-Process -FilePath \$exe -ArgumentList \$arguments -PassThru
    # Read now: a process object reports no exit code without its handle.
    \$null = \$p.Handle
    if (-not \$p.WaitForExit(\$minutes * 60000)) {
        \$p.Kill()
        throw "\$exe ran past \$minutes minutes"
    }
    \$global:LASTEXITCODE = \$p.ExitCode
}

# Before anything builds: Defender's scan of a build's tens of thousands of
# small files takes most of a core.
Step "Defender exclusions" {
    Add-MpPreference -ExclusionPath ${quoted([...windowsDefenderPaths, ...vm.defenderPaths])}
    Add-MpPreference -ExclusionProcess ${quoted([...windowsDefenderProcesses, ...vm.defenderProcesses])}
}

# Win32 long paths, for Bazel's deep output trees.
Step "long paths" {
    Set-ItemProperty -Path "HKLM:\\SYSTEM\\CurrentControlSet\\Control\\FileSystem" -Name LongPathsEnabled -Value 1 -Type DWord -Force
}

New-Item -ItemType Directory -Force -Path C:\\vm_setup, C:\\bazelisk | Out-Null

# The sysprep script's OpenSSH, Google's package, is from 2022 and has no
# post-quantum key exchange, so a client that accepts nothing else cannot
# connect. Newer files under the same service, configuration and firewall rule.
Step "update OpenSSH" {
    \$ssh = "C:\\Program Files\\OpenSSH"
    # A file only the newer release has.
    if (-not (Test-Path "\$ssh\\sshd-session.exe")) {
        Get-Checked '${windowsOpenSsh.url}' C:\\vm_setup\\openssh.zip '${windowsOpenSsh.sha256}'
        Expand-Archive C:\\vm_setup\\openssh.zip C:\\vm_setup\\openssh -Force
        Stop-Service sshd -Force
        # Moved aside, not overwritten: Windows lets a file another process
        # has loaded be renamed only.
        Get-ChildItem \$ssh -File | Rename-Item -NewName { "\$(\$_.Name).old" }
        Copy-Item C:\\vm_setup\\openssh\\OpenSSH-Win64\\* \$ssh -Recurse -Force
        Start-Service sshd
    }
}

# Git without its Unix tools on PATH (PathOption=Cmd): their link.exe and
# find.exe shadow MSVC's and Windows', and break Bazel's C++ actions. Its
# bash is BAZEL_SH.
Step "install Git" {
    if (-not (Test-Path "C:\\Program Files\\Git\\cmd\\git.exe")) {
        Get-Checked '${windowsGitInstaller.url}' C:\\vm_setup\\git.exe '${windowsGitInstaller.sha256}'
        Install-Checked C:\\vm_setup\\git.exe @('/VERYSILENT', '/NORESTART', '/NOCANCEL', '/SP-', '/SUPPRESSMSGBOXES', '/o:PathOption=Cmd') 15
    }
}

# bazelisk, as bazel: it runs the version each workspace's .bazelversion names.
Step "install bazelisk" {
    Get-Checked '${windowsBazelisk.url}' C:\\bazelisk\\bazel.exe '${windowsBazelisk.sha256}'
    \$path = [System.Environment]::GetEnvironmentVariable("Path", "Machine")
    if (\$path -notlike "*C:\\bazelisk*") {
        [System.Environment]::SetEnvironmentVariable("Path", "\$path;C:\\bazelisk", "Machine")
    }
}

Step "install the Visual C++ runtime" {
    Get-Checked 'https://aka.ms/vs/17/release/vc_redist.x64.exe' C:\\vm_setup\\vc_redist.exe ''
    Install-Checked C:\\vm_setup\\vc_redist.exe @('/install', '/quiet', '/norestart') 15
}

Step "install the Visual Studio C++ build tools" {
    if (-not (Test-Path "C:\\Program Files (x86)\\Microsoft Visual Studio\\2022\\BuildTools\\VC\\Tools\\MSVC")) {
        Get-Checked 'https://aka.ms/vs/17/release/vs_buildtools.exe' C:\\vm_setup\\vs_buildtools.exe ''
        Install-Checked C:\\vm_setup\\vs_buildtools.exe @('--quiet', '--wait', '--norestart', '--nocache', '--add', 'Microsoft.VisualStudio.Workload.VCTools', '--includeRecommended') 45
    }
}

Step "Bazel environment" {
    [System.Environment]::SetEnvironmentVariable("BAZEL_VC", "C:\\Program Files (x86)\\Microsoft Visual Studio\\2022\\BuildTools\\VC", "Machine")
    # Bazel's test setup needs a bash; without one every test target fails
    # analysis with "No suitable shell toolchain found".
    [System.Environment]::SetEnvironmentVariable("BAZEL_SH", "C:\\Program Files\\Git\\usr\\bin\\bash.exe", "Machine")
}

# Server Manager would take the foreground at every logon.
Step "disable Server Manager" {
    schtasks /Change /TN "\\Microsoft\\Windows\\Server Manager\\ServerManager" /DISABLE
}

${vm.startup}

Set-Content -Path '$windowsStartupMarker' -Value "STARTUP_COMPLETE"
''';
}

/// Creates the Windows VM [args] describe and waits for its startup script.
Future<void> createWindowsVm(
  List<String> args, {
  WindowsVm vm = const WindowsVm(),
}) async {
  final CreateArgs parsed;
  try {
    parsed = CreateArgs.parse(
      args,
      defaultName: vm.defaultName,
      defaultMachineType: vm.machineType,
      defaultDiskSize: vm.diskSize,
    );
  } on FormatException catch (e) {
    stderr.writeln(
      '${e.message}\n'
      '${_usage('create_windows_vm', vm.machineType, vm.diskSize)}',
    );
    exit(2);
  }
  final name = parsed.name;
  _describe(name, 'Windows', parsed, _windowsImageFamily, await zone());

  final tmp = Directory.systemTemp.createTempSync('windows_vm_');
  try {
    final specialize = File('${tmp.path}/specialize.ps1')
      ..writeAsStringSync(windowsSpecializeScript(vm));
    final startup = File('${tmp.path}/startup.ps1')
      ..writeAsStringSync(windowsStartupScript(vm));
    await gcloud([
      'compute',
      'instances',
      'create',
      name,
      ..._common(parsed, await zone()),
      '--image-family=$_windowsImageFamily',
      '--image-project=$_windowsImageProject',
      if (vm.displayDevice) '--enable-display-device',
      '--metadata=enable-windows-ssh=TRUE',
      '--metadata-from-file=sysprep-specialize-script-ps1=${specialize.path},'
          'windows-startup-script-ps1=${startup.path}',
      // SSD: a Bazel build is tens of thousands of small file writes and
      // deletes; on a standard disk one build took 60+ minutes that took 9 on
      // an SSD.
      '--boot-disk-type=pd-ssd',
    ]);
  } finally {
    tmp.deleteSync(recursive: true);
  }

  // Sysprep, a reboot and the guest agent come before SSH; it has been seen
  // to take more than 25 minutes on a VM that was healthy soon after.
  await waitForSsh(name, timeout: const Duration(minutes: 30));
  stdout
    ..writeln('Waiting for the startup script (about 15 minutes) ...')
    // An agent driving this tool once stopped hearing from this wait and
    // never checked again, leaving the VM running for two days. Until the
    // wait is known to be reliable, tell whoever runs it not to rely on it.
    ..writeln(
      'This wait has been seen to stop reporting. Check the progress '
      'yourself every few minutes:\n'
      '  gcloud compute ssh $name --command '
      '\'cmd /c "type $windowsStartupMarker & type $windowsStartupProgress"\'',
    );
  final reason = await waitForWindowsStartup(
    name,
    budget: const Duration(minutes: 30),
  );
  if (reason != null) {
    stderr.writeln(
      '$reason\nReplace the VM rather than wait: '
      'gcloud compute instances delete $name --quiet',
    );
    exit(1);
  }
  _ready(name, parsed);
}

/// Waits up to [budget] for a Windows VM's startup script, printing the step
/// it is on. Returns null when it finished, else why it did not.
Future<String?> waitForWindowsStartup(
  String vmName, {
  required Duration budget,
}) async {
  final deadline = DateTime.now().add(budget);
  var last = '';
  while (true) {
    final r = await ssh(
      vmName,
      'cmd /c "type $windowsStartupMarker & type $windowsStartupProgress"',
      quiet: true,
      timeout: const Duration(minutes: 2),
    );
    final out = r.stdout.toString();
    if (out.contains('STARTUP_COMPLETE')) return null;
    final failed = RegExp('STARTUP_FAILED[^\r\n]*').firstMatch(out);
    if (failed != null) return '$vmName: ${failed[0]}';
    final step = out.trim().split(RegExp(r'\r?\n')).last;
    if (step != last) stdout.writeln('  $step');
    last = step;
    if (DateTime.now().isAfter(deadline)) {
      return '$vmName: the startup script did not finish in $budget; '
          'it was at: $last';
    }
    await Future<void>.delayed(const Duration(seconds: 20));
  }
}

List<String> _common(CreateArgs args, String zone) => [
  '--zone=$zone',
  '--machine-type=${args.machineType}',
  '--boot-disk-size=${args.diskSize}',
  // SPOT costs a fraction of standard. The zone may reclaim the VM at any
  // time; DELETE then stops it costing anything, and takes its caches with
  // it, which the e2e runner's --remote-cache keeps.
  '--provisioning-model=SPOT',
  '--instance-termination-action=DELETE',
  // GCP deletes the VM at this age whatever else happens; see
  // [defaultMaxRunDuration].
  '--max-run-duration=${args.maxRunDuration.inHours}h',
  // storage-rw: the e2e runner's --remote-cache, a bucket the VMs share.
  '--scopes=default,storage-rw',
];

void _describe(
  String name,
  String os,
  CreateArgs args,
  String image,
  String zone,
) {
  stdout
    ..writeln('Creating $os VM $name')
    ..writeln('  Zone: $zone')
    ..writeln('  Machine type: ${args.machineType}')
    ..writeln('  Boot disk: ${args.diskSize}')
    ..writeln('  Image: $image')
    ..writeln('  SPOT: deleted when preempted')
    ..writeln(
      '  Deleted by GCP after ${args.maxRunDuration.inHours}h '
      '(--max-run-duration=<hours>h for longer)',
    );
}

void _ready(String name, CreateArgs args) {
  stdout
    ..writeln(
      '\n$name is ready. GCP deletes it ${args.maxRunDuration.inHours}h '
      'after it started; delete it sooner when done:',
    )
    ..writeln('  gcloud compute instances delete $name --quiet');
}
