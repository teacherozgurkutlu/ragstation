[CmdletBinding()]
param(
    [string[]]$Folders,
    [string]$ComposeOverride,
    [string]$ProjectName,
    [switch]$ChooseFolders,
    [switch]$ConfigureOnly,
    [switch]$Build
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$generatedFile = Join-Path $projectRoot '.local/compose.sources.json'
$rootInContainer = '/rag-local-sources'

if ($ChooseFolders -or $Folders.Count -gt 0 -or !(Test-Path -LiteralPath $generatedFile)) {
    if ($Folders.Count -eq 0) {
        $Folders = @()
        Add-Type -AssemblyName System.Windows.Forms
        $drives = [IO.DriveInfo]::GetDrives() | Where-Object IsReady
        Write-Host ('Available drives: ' + (($drives | ForEach-Object Name) -join ', '))
        Write-Host 'Choose each source folder. Click Cancel when you are done.'
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.RootFolder = [Environment+SpecialFolder]::MyComputer
        $dialog.ShowNewFolderButton = $false
        try {
            while ($true) {
                $dialog.Description = 'Choose a folder RAGStation may read. Cancel finishes the selection.'
                if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { break }
                $Folders += $dialog.SelectedPath
                Write-Host "Selected: $($dialog.SelectedPath)"
            }
        } finally {
            $dialog.Dispose()
        }
    }

    if ($Folders.Count -eq 0) {
        Write-Host 'No folders selected.'
        return
    }

    $seen = @{}
    $mounts = foreach ($folder in $Folders) {
        $item = Get-Item -LiteralPath $folder
        if (!$item.PSIsContainer -or $item.PSProvider.Name -ne 'FileSystem' -or $item.FullName -notmatch '^[A-Za-z]:\\') {
            throw "Choose a folder on a Windows drive: $folder"
        }
        $source = $item.FullName
        if ($seen.ContainsKey($source)) { continue }
        $seen[$source] = $true
        $drive = $source.Substring(0, 1).ToUpperInvariant()
        $leaf = $item.Name -replace '[\\/:*?"<>|\p{Cc}]', '-'
        if ($leaf -match '[^\s.-]') { $label = "$drive - $leaf" } else { $label = "$drive drive" }
        if ($label.Length -gt 60) { $label = $label.Substring(0, 60) }
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($source.ToUpperInvariant()))
        } finally {
            $sha.Dispose()
        }
        $suffix = [BitConverter]::ToString($hash, 0, 5).Replace('-', '').ToLowerInvariant()
        @{
            type = 'bind'
            source = $source.Replace('\', '/').Replace('$', '$$')
            target = "$rootInContainer/$label [$suffix]".Replace('$', '$$')
            read_only = $true
            bind = @{ create_host_path = $false }
        }
    }

    $configuration = @{
        services = @{
            backend = @{
                environment = @{ RAG_LOCAL_SOURCE_ROOT = $rootInContainer }
                volumes = @($mounts)
            }
        }
    }
    New-Item -ItemType Directory -Path (Split-Path -Parent $generatedFile) -Force | Out-Null
    [IO.File]::WriteAllText($generatedFile, ($configuration | ConvertTo-Json -Depth 10))
    Write-Host "Saved read-only sources to $generatedFile"
}

if ($ConfigureOnly) { return }

$composeArguments = @('compose', '-f', (Join-Path $projectRoot 'docker-compose.yml'))
if ($ProjectName) { $composeArguments += @('-p', $ProjectName) }
if ($ComposeOverride) { $composeArguments += @('-f', (Resolve-Path -LiteralPath $ComposeOverride).Path) }
$composeArguments += @('-f', $generatedFile)
$upArguments = @('up', '-d')
if ($Build) { $upArguments += '--build' }
& docker @composeArguments @upArguments
if ($LASTEXITCODE -ne 0) { throw "Docker Compose exited with code $LASTEXITCODE." }
