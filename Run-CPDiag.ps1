# Run-CPDiag.ps1
# Downloads the latest CPDiag.ps1 from the private GitHub repository,
# verifies the GitHub Git-blob SHA, and runs it locally as administrator.

$ErrorActionPreference = 'Stop'

$Owner      = 'moonpaper82-spec'
$Repository = 'CPDiag'
$Branch     = 'main'
$FilePath   = 'CPDiag.ps1'

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Elevate the launcher first. The token prompt and download will occur in the
# elevated process, and CPDiag will inherit that elevated session.
if (-not (Test-IsAdministrator)) {
    if ([string]::IsNullOrWhiteSpace($PSCommandPath)) {
        Write-Host 'Save this launcher as Run-CPDiag.ps1, then run it again.' -ForegroundColor Yellow
        exit 1
    }

    $quotedScript = '"' + $PSCommandPath + '"'
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File $quotedScript"

    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $arguments -Wait
    }
    catch {
        Write-Host "Elevation was cancelled or failed: $($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
    exit
}

Write-Host ''
Write-Host 'CPDiag Launcher' -ForegroundColor Cyan
Write-Host '---------------' -ForegroundColor Cyan
Write-Host 'Enter a GitHub fine-grained token with Contents: Read-only access to the CPDiag repository.'
Write-Host 'The token is requested each time and is not saved by this launcher.'
Write-Host ''

$secureToken = $null
$token = $null
$tempFile = Join-Path $env:TEMP ("CPDiag-" + [guid]::NewGuid().ToString('N') + '.ps1')

try {
    $secureToken = Read-Host 'GitHub token' -AsSecureString
    if ($null -eq $secureToken -or $secureToken.Length -eq 0) {
        throw 'No token was entered.'
    }

    $token = [System.Net.NetworkCredential]::new('', $secureToken).Password

    $headers = @{
        Authorization = "Bearer $token"
        Accept = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
        'User-Agent' = 'CPDiag-Launcher'
    }

    $encodedPath = [Uri]::EscapeDataString($FilePath)
    $apiUrl = "https://api.github.com/repos/$Owner/$Repository/contents/$encodedPath`?ref=$Branch"

    Write-Host ''
    Write-Host 'Downloading the latest CPDiag from GitHub...' -ForegroundColor Cyan

    $response = Invoke-RestMethod -Uri $apiUrl -Headers $headers -Method Get

    if ($response.type -ne 'file') {
        throw 'GitHub did not return a file.'
    }
    if ($response.encoding -ne 'base64' -or [string]::IsNullOrWhiteSpace($response.content)) {
        throw 'GitHub did not return the expected Base64 file content.'
    }

    $bytes = [Convert]::FromBase64String(($response.content -replace '\s', ''))

    if ($bytes.Length -ne [int64]$response.size) {
        throw "File size verification failed. GitHub reported $($response.size) bytes; received $($bytes.Length) bytes."
    }

    # Verify GitHub's SHA-1 Git blob identifier:
    # SHA1(UTF8("blob <length>\0") + file bytes)
    $headerBytes = [System.Text.Encoding]::UTF8.GetBytes("blob $($bytes.Length)`0")
    $blobBytes = New-Object byte[] ($headerBytes.Length + $bytes.Length)
    [Array]::Copy($headerBytes, 0, $blobBytes, 0, $headerBytes.Length)
    [Array]::Copy($bytes, 0, $blobBytes, $headerBytes.Length, $bytes.Length)

    $sha1 = [System.Security.Cryptography.SHA1]::Create()
    try {
        $computedSha = ([BitConverter]::ToString($sha1.ComputeHash($blobBytes))).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $sha1.Dispose()
    }

    if ($computedSha -ne $response.sha.ToLowerInvariant()) {
        throw 'Integrity verification failed: the downloaded file does not match GitHub file metadata.'
    }

    [System.IO.File]::WriteAllBytes($tempFile, $bytes)

    Write-Host "Verified download: $($bytes.Length) bytes" -ForegroundColor Green
    Write-Host "GitHub commit: $($response.sha)" -ForegroundColor DarkGray
    Write-Host ''
    Write-Host 'Starting CPDiag as administrator...' -ForegroundColor Green

    # CPDiag's own self-elevation check will see this process is already elevated.
    & $tempFile
}
catch {
    Write-Host ''
    Write-Host "CPDiag could not be started: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Check that the token is valid, has access to this private repository, and has not expired.' -ForegroundColor Yellow
    Read-Host 'Press Enter to close'
    exit 1
}
finally {
    if (Test-Path -LiteralPath $tempFile) {
        Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
    }

    $token = $null
    $secureToken = $null
    $headers = $null
    $response = $null
    $bytes = $null
    $blobBytes = $null
    $headerBytes = $null
}
