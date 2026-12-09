# Build the uConsole Raspberry Pi OS images with pi-gen inside Docker
# Desktop on Windows. build.cmd runs this script without changing the
# PowerShell execution policy. See README.md.
#
# Arguments are read from $args rather than a param() block, so options
# keep the same spelling as build.sh (--workdir, --continue, ...).

$here = $PSScriptRoot
$repo = Split-Path -Parent $here
$imageTag = 'pi-gen'
$workDir = Join-Path $repo 'work'
$deployDir = Join-Path $repo 'deploy'
$config = Join-Path $repo 'config'
$diskSizeGb = '32'
$fresh = '1'

function Show-Usage {
	Write-Host @"
Usage: build.ps1 [--workdir DIR] [--deploy DIR] [--config FILE] [--disk-size GB] [--continue]
   or: build.cmd (same options)

Runs pi-gen's build.sh in a privileged Docker container.

  --workdir, -w DIR   Folder for the work disk image (pi-gen-work.ext4),
                      default: $workDir
  --deploy, -d DIR    Folder for the finished images,
                      default: $deployDir
  --config, -c FILE   pi-gen config file, default: $config
  --disk-size, -s GB  Size of the work disk in GiB (default: $diskSizeGb).
                      On Windows the disk image takes this much space at once.
  --continue          Keep the previous work disk instead of starting from
                      an empty one (like pi-gen's CONTINUE=1)
  --help, -h          Show this help
"@
}

for ($i = 0; $i -lt $args.Count; $i++) {
	$arg = [string]$args[$i]
	if ($arg -cin @('--workdir', '-w', '--deploy', '-d', '--config', '-c', '--disk-size', '-s')) {
		if ($i + 1 -ge $args.Count) {
			Write-Error "$arg needs a value"
			exit 1
		}
		$i++
		$value = [string]$args[$i]
		switch -CaseSensitive ($arg) {
			{ $_ -in '--workdir', '-w' } { $workDir = $value }
			{ $_ -in '--deploy', '-d' } { $deployDir = $value }
			{ $_ -in '--config', '-c' } { $config = $value }
			{ $_ -in '--disk-size', '-s' } { $diskSizeGb = $value }
		}
	}
	elseif ($arg -ceq '--continue') {
		$fresh = '0'
	}
	elseif ($arg -ceq '--help' -or $arg -ceq '-h') {
		Show-Usage
		exit 0
	}
	else {
		Write-Error "Unknown argument: $arg"
		Show-Usage
		exit 1
	}
}

if ($diskSizeGb -notmatch '^[0-9]+$' -or [int64]$diskSizeGb -lt 1) {
	Write-Error "--disk-size must be a whole number of GiB, got: $diskSizeGb"
	exit 1
}
if (-not (Test-Path -LiteralPath $config -PathType Leaf)) {
	Write-Error "Config file not found: $config"
	exit 1
}
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
	Write-Error 'docker not found. Install Docker Desktop.'
	exit 1
}
& docker info *> $null
if ($LASTEXITCODE -ne 0) {
	Write-Error "Docker isn't running ('docker info' failed). Start Docker Desktop and try again."
	exit 1
}

New-Item -ItemType Directory -Force -Path $workDir, $deployDir | Out-Null
$workDir = (Resolve-Path -LiteralPath $workDir).Path
$deployDir = (Resolve-Path -LiteralPath $deployDir).Path
$config = (Resolve-Path -LiteralPath $config).Path

Write-Host "== Building the $imageTag container image =="
& docker build --build-arg BASE_IMAGE=debian:trixie -t $imageTag $repo
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$gitHash = ''
if (Get-Command git -ErrorAction SilentlyContinue) {
	$gitHash = (& git -C $repo rev-parse HEAD 2>$null | Out-String).Trim()
}

$runArgs = @('run', '--rm', '--init', '--privileged')
if (-not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected) {
	$runArgs += '-it'
}
$runArgs += @(
	'-e', "GIT_HASH=$gitHash",
	'-v', "${workDir}:/host-work",
	'-v', "${deployDir}:/pi-gen/deploy",
	'-v', "${config}:/config:ro",
	$imageTag,
	'bash', '-c', "tr -d '\r' < /pi-gen/uconsole-docker/in-container.sh > /tmp/in-container.sh && exec bash /tmp/in-container.sh $diskSizeGb $fresh"
)

Write-Host '== Running the build =='
Write-Host "Work disk: $(Join-Path $workDir 'pi-gen-work.ext4')"
Write-Host "Images:    $deployDir"
& docker @runArgs
$rc = $LASTEXITCODE
Write-Host "Images are in $deployDir"
exit $rc
