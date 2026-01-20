<#
.SYNOPSIS
SCRIPT 2: PHOTO / SAFE MODE PROCESSOR
- Sequential processing (Safety first)
- Catches files that failed Script 1
- Applies resizing fix (ceil/scale) for odd dimensions
#>

# --- GLOBAL CONFIGURATION ---
$sourceDir = "C:\Users\music\Pictures\PHOTOS"          
$destDir   = "C:\Users\music\Pictures\Compressed Video" 

# EXTENSIONS TO SCAN
$videoExt = @(".mkv", ".mp4", ".avi", ".mov", ".webm", ".m4v", ".wmv", ".mts", ".m2ts", ".3gp", ".flv")

# --- END CONFIGURATION ---

# Ensure destination exists
if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }

Clear-Host
Write-Host "==========================================" -ForegroundColor Green
Write-Host "   PHASE 2: PHOTO / SAFE MODE PROCESSING  " -ForegroundColor Green
Write-Host "   (Catching files that failed Phase 1)   " -ForegroundColor Green
Write-Host "==========================================" -ForegroundColor Green

# Fetch Files
$files = @(Get-ChildItem -Path $sourceDir -Recurse | Where-Object { $videoExt -contains $_.Extension.ToLower() })
$maxSafeJobs = 1 # Force single thread for safety
$activeSafeJobs = @()
$videoIndex = 0

while (($videoIndex -lt $files.Count) -or ($activeSafeJobs.Count -gt 0)) {
    
    # 1. CLEANUP & ERROR CHECKING
    foreach ($job in @($activeSafeJobs)) {
        if ($job.HasExited) {
            $activeSafeJobs = @($activeSafeJobs | Where-Object { $_.Id -ne $job.Id })
        }
    }

    # 2. START NEW JOBS
    while ($activeSafeJobs.Count -lt $maxSafeJobs -and $videoIndex -lt $files.Count) {
        $file = $files[$videoIndex]
        $videoIndex++

        # Path Setup
        $relativePath = $file.FullName.Substring($sourceDir.Length)
        if ($relativePath.StartsWith("\")) { $relativePath = $relativePath.Substring(1) }
        $relativePathWithoutExt = [System.IO.Path]::ChangeExtension($relativePath, ".mp4")
        $outputFile = Join-Path $destDir $relativePathWithoutExt
        $outputFolder = Split-Path $outputFile
        
        if (-not (Test-Path $outputFolder)) { New-Item -ItemType Directory -Path $outputFolder -Force | Out-Null }

        # --- KEY DIFFERENCE: SKIPPING ---
        # If Script 1 successfully made the file (>1KB), this script skips it.
        if (Test-Path $outputFile) {
            $existingItem = Get-Item $outputFile
            if ($existingItem.Length -gt 1024) { continue }
        }

        Write-Host "Encoding (Safe Mode): $($file.Name)" -ForegroundColor Green

        # Probe Audio
        $audioCheck = ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 $file.FullName
        $hasAudio = -not [string]::IsNullOrWhiteSpace($audioCheck)

        # BUILD ARGUMENTS (SAFE MODE STYLE)
        # Includes scale=ceil(iw/2)*2... to fix odd-dimension crashes
        $ffmpegArgs = @(
            "-i", "`"$($file.FullName)`"",
            "-map", "0:v:0",
            "-c:v", "hevc_nvenc",
            "-b:v", "5500k",
            "-vf", "scale=ceil(iw/2)*2:ceil(ih/2)*2", 
            "-gpu", "0"
        )

        if ($hasAudio) { 
            $ffmpegArgs += ("-map", "0:a:0", "-c:a", "libopus", "-b:a", "192k") 
        }

        $ffmpegArgs += ("-pix_fmt", "yuv420p", "-c:s", "copy", "-c:d", "copy", "-map_metadata", "0", "-y", "`"$outputFile`"")

        # Start 
        $p = Start-Process -FilePath "ffmpeg" -ArgumentList $ffmpegArgs -NoNewWindow -PassThru
        $activeSafeJobs += $p
    }
    
    # Update Title
    $host.ui.RawUI.WindowTitle = "Safe Mode Processing: $($videoIndex) / $($files.Count)"
    Start-Sleep -Milliseconds 250
}

Write-Host "All Processing Complete!" -ForegroundColor Green