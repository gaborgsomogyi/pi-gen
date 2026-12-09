# Publish the finished uConsole Raspberry Pi OS images as a GitHub release,
# on Windows. release.cmd runs this script without changing the PowerShell
# execution policy. See README.md.
#
# Arguments are read from $args rather than a param() block, so options
# keep the same spelling as release.sh (--tag, --publish, ...).

$here = $PSScriptRoot
$repoDir = Split-Path -Parent $here
$imageTag = 'pi-gen-release'
$deployDir = Join-Path $repoDir 'deploy'
$date = ''
$tag = ''
$title = ''
$notesFile = ''
$repo = ''
$publish = $false
$dryRun = $false

function Show-Usage {
	Write-Host @"
Usage: release.ps1 --tag TAG [--date YYYY-MM-DD] [--title TEXT] [--notes-file FILE] [--deploy DIR] [--repo OWNER/NAME] [--publish] [--dry-run]
   or: release.cmd (same options)

Uploads the images of one build from the deploy folder as a GitHub release:
compressed (.img.bz2), split into parts when over GitHub's 2 GiB file
limit, with each image's .info file and SHA256SUMS. The release tag points
at the commit the images were built from.

  --tag TAG           Release tag to create, e.g. trixie-2026-12-09
  --date YYYY-MM-DD   Which build's images to release, by the date in their
                      names (default: the newest)
  --title TEXT        Release title (default: "uConsole CM4 Raspberry Pi OS TAG")
  --notes-file FILE   Release notes (default: generated, with join, check
                      and flash instructions)
  --deploy, -d DIR    Folder holding the images, default: $deployDir
  --repo OWNER/NAME   GitHub repository (default: this checkout's origin)
  --publish           Publish right away. Without it the release is created
                      as a draft to review and publish on GitHub.
  --dry-run           Prepare the release files and show what would be
                      uploaded, without creating the release
  --help, -h          Show this help
"@
}

for ($i = 0; $i -lt $args.Count; $i++) {
	$arg = [string]$args[$i]
	if ($arg -cin @('--tag', '--date', '--title', '--notes-file', '--deploy', '-d', '--repo')) {
		if ($i + 1 -ge $args.Count) {
			Write-Error "$arg needs a value"
			exit 1
		}
		$i++
		$value = [string]$args[$i]
		switch -CaseSensitive ($arg) {
			'--tag' { $tag = $value }
			'--date' { $date = $value }
			'--title' { $title = $value }
			'--notes-file' { $notesFile = $value }
			{ $_ -in '--deploy', '-d' } { $deployDir = $value }
			'--repo' { $repo = $value }
		}
	}
	elseif ($arg -ceq '--publish') {
		$publish = $true
	}
	elseif ($arg -ceq '--dry-run') {
		$dryRun = $true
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

if (-not $tag) {
	Show-Usage
	exit 1
}
if ($date -and $date -notmatch '^\d{4}-\d{2}-\d{2}$') {
	Write-Error "--date must look like YYYY-MM-DD, got: $date"
	exit 1
}
foreach ($cmd in 'gh', 'docker') {
	if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
		Write-Error "$cmd not found."
		exit 1
	}
}
& gh auth status *> $null
if ($LASTEXITCODE -ne 0) {
	Write-Error "gh isn't logged in. Run: gh auth login"
	exit 1
}
& docker info *> $null
if ($LASTEXITCODE -ne 0) {
	Write-Error "Docker isn't running ('docker info' failed). Start Docker Desktop and try again."
	exit 1
}
if ($notesFile -and -not (Test-Path -LiteralPath $notesFile -PathType Leaf)) {
	Write-Error "Notes file not found: $notesFile"
	exit 1
}

if (-not $repo) {
	$origin = (& git -C $repoDir remote get-url origin 2>$null | Out-String).Trim()
	$repo = $origin -replace '^(git@github\.com:|https://github\.com/)', '' -replace '\.git$', ''
}
if ($repo -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
	Write-Error "Can't tell the GitHub repository (got: $repo). Pass --repo OWNER/NAME."
	exit 1
}

$deployDir = (Resolve-Path -LiteralPath $deployDir).Path
$built = @(Get-ChildItem -LiteralPath $deployDir -File |
	Where-Object { $_.Name -match '^\d{4}-\d{2}-\d{2}-.*\.img$' })
if (-not $date -and $built.Count -gt 0) {
	$date = ($built | ForEach-Object { $_.Name.Substring(0, 10) } | Sort-Object -Unique | Select-Object -Last 1)
}
$images = @($built | Where-Object { $_.Name.StartsWith("$date-") } | ForEach-Object { $_.Name })
if ($images.Count -eq 0) {
	Write-Error "No $(if ($date) { $date } else { 'YYYY-MM-DD' })-*.img images in $deployDir. Build first."
	exit 1
}

& gh release view $tag --repo $repo *> $null
if ($LASTEXITCODE -eq 0) {
	Write-Error "$repo already has a release $tag. Pick another tag or delete that release first."
	exit 1
}

& docker build -q -t $imageTag -f (Join-Path $here 'release.Dockerfile') $here | Out-Null
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$prepareScript = Join-Path $here 'release-prepare.sh'
function Invoke-InContainer {
	& docker run --rm -v "${deployDir}:/data" -v "${prepareScript}:/src/release-prepare.sh:ro" `
		$imageTag bash /src/release-prepare.sh @args
}

$commit = (Invoke-InContainer commit @images | Out-String).Trim()
if ($LASTEXITCODE -ne 0) { exit 1 }
$onGitHub = (& gh api "repos/$repo/commits/$commit" --jq .sha 2>$null | Out-String).Trim()
if ($onGitHub -ne $commit) {
	Write-Error "The images were built from commit $commit, which isn't on GitHub ($repo). Push it first."
	exit 1
}

Write-Host "== Release $tag of $repo, commit $commit, images: $($images -join ' ') =="
Invoke-InContainer prepare $tag $repo $commit @images
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$out = Join-Path $deployDir "release\$tag"
$assets = @(Get-Content -LiteralPath (Join-Path $out 'assets.txt') |
	Where-Object { $_ } | ForEach-Object { Join-Path $deployDir ($_ -replace '/', '\') })
if (-not $notesFile) { $notesFile = Join-Path $out 'notes.md' }
if (-not $title) { $title = "uConsole CM4 Raspberry Pi OS $tag" }

$createArgs = @('release', 'create', $tag) + $assets + @(
	'--repo', $repo, '--target', $commit, '--title', $title, '--notes-file', $notesFile)
if (-not $publish) { $createArgs += '--draft' }

if ($dryRun) {
	Write-Host "== Dry run: would upload $($assets.Count) files =="
	$assets | ForEach-Object { Write-Host "  $_" }
	Write-Host "with: gh release create $tag <files> --repo $repo --target $commit --title `"$title`" --notes-file $notesFile$(if (-not $publish) { ' --draft' })"
	exit 0
}

Write-Host "== Uploading $($assets.Count) files =="
& gh @createArgs
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
if ($publish) {
	Write-Host 'Published.'
}
else {
	Write-Host 'Created as a draft: review it on GitHub, then publish it there.'
}
