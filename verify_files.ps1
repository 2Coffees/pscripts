<#
.SYNOPSIS
    Verifies media files between Input and Output.
    Trusts Hash matches over Image Validator to avoid false positives.
#>

param (
    [Parameter(Mandatory=$true)]
    [string]$InputPath,

    [Parameter(Mandatory=$true)]
    [string]$OutputPath
)

# --- Configuration ---
$imageExtensions = @('.jpg', '.jpeg', '.png', '.bmp', '.gif', '.tiff', '.ico')
$videoExtensions = @('.mp4', '.mov', '.avi', '.mkv', '.wmv', '.flv', '.webm', '.m4v')
$allExtensions = $imageExtensions + $videoExtensions

Add-Type -AssemblyName System.Drawing

# --- Lists ---
$missingFiles = @()
$corruptedFiles = @()
$scannedCount = 0

if (-not (Test-Path $InputPath)) { Write-Error "Input path not found."; exit }
if (-not (Test-Path $OutputPath)) { Write-Error "Output path not found."; exit }

Write-Host "Scanning input directory..." -ForegroundColor Cyan
$inputFiles = Get-ChildItem -Path $InputPath -Recurse | Where-Object { 
    $_.Extension -in $allExtensions -and -not $_.PSIsContainer 
}

$totalFiles = $inputFiles.Count
Write-Host "Found $totalFiles media files to verify." -ForegroundColor Cyan

foreach ($iFile in $inputFiles) {
    $scannedCount++
    
    # Calculate relative path
    $relativePath = $iFile.FullName.Substring($InputPath.Length)
    if ($relativePath.StartsWith("\") -or $relativePath.StartsWith("/")) {
        $relativePath = $relativePath.Substring(1)
    }
    
    $oFilePath = Join-Path -Path $OutputPath -ChildPath $relativePath

    # Progress
    $percent = [math]::Round(($scannedCount / $totalFiles) * 100)
    Write-Progress -Activity "Verifying Media" -Status "$($iFile.Name)" -PercentComplete $percent

    # 1. Check Missing
    if (-not (Test-Path $oFilePath)) {
        $missingFiles += $iFile.FullName
        continue 
    }

    # 2. Check Integrity (Hash)
    try {
        $iHash = Get-FileHash -Path $iFile.FullName -Algorithm MD5
        $oHash = Get-FileHash -Path $oFilePath -Algorithm MD5

        if ($iHash.Hash -ne $oHash.Hash) {
            $corruptedFiles += [PSCustomObject]@{
                Path = $oFilePath
                Reason = "CRITICAL: Hash Mismatch (File did not copy correctly)"
            }
            continue
        }
    }
    catch {
        $corruptedFiles += [PSCustomObject]@{
            Path = $oFilePath
            Reason = "Read Error: $($_.Exception.Message)"
        }
        continue
    }

    # 3. Check Image Validity (With False Positive Protection)
    if ($iFile.Extension -in $imageExtensions) {
        $imgObj = $null
        try {
            # Try to load Output
            $imgObj = [System.Drawing.Image]::FromFile($oFilePath)
        }
        catch {
            # OUTPUT FAILED. Now check Input to see if it's a False Positive.
            $inputFailed = $false
            try {
                $testInput = [System.Drawing.Image]::FromFile($iFile.FullName)
                $testInput.Dispose()
            }
            catch {
                $inputFailed = $true
            }

            if ($inputFailed) {
                # Both failed, so it's just a format quirk, not corruption.
                # We do nothing. The Hash matched, so it's fine.
            }
            else {
                # Input worked, Output failed. Real corruption.
                $corruptedFiles += [PSCustomObject]@{
                    Path = $oFilePath
                    Reason = "Image Corruption (Input opens, Output does not)"
                }
            }
        }
        finally {
            if ($imgObj) { $imgObj.Dispose() }
        }
    }
}

Write-Progress -Activity "Verifying Media" -Completed

# --- Report ---

Write-Host "`n================ REPORT ================" -ForegroundColor White

if ($missingFiles.Count -eq 0 -and $corruptedFiles.Count -eq 0) {
    Write-Host "SUCCESS: All files exist and match the input exactly." -ForegroundColor Green
}
else {
    if ($missingFiles.Count -gt 0) {
        Write-Host "`n[!] MISSING FILES ($($missingFiles.Count)):" -ForegroundColor Yellow
        $missingFiles | ForEach-Object { Write-Host " - $_" }
    }

    if ($corruptedFiles.Count -gt 0) {
        Write-Host "`n[!] BROKEN FILES ($($corruptedFiles.Count)):" -ForegroundColor Red
        foreach ($c in $corruptedFiles) {
            Write-Host " - Path: $($c.Path)"
            Write-Host "   Issue: $($c.Reason)" -ForegroundColor DarkGray
        }
    }
}

Write-Host "`nDone."