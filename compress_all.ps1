<#
.SYNOPSIS
COMBINED PROCESSOR:
1. Runs Parallel Video Encoder (Fast, Multi-Job)
2. Runs Safe Mode/Photo Encoder (Sequential, Resizing Fix for Odd Dimensions)
#>

# --- GLOBAL CONFIGURATION ---
$sourceDir = "C:\Users\music\Pictures\PHOTOS"          
$destDir   = "C:\Users\music\Pictures\Compressed Video" 
$gpuType   = "nvidia" 

# EXTENSIONS TO SCAN
$videoExt = @(".mkv", ".mp4", ".avi", ".mov", ".webm", ".m4v", ".wmv", ".mts", ".m2ts", ".3gp", ".flv")

# --- PHASE 1 CONFIG (VIDEO/PARALLEL) ---
$maxConcurrentJobs = 2       # How many videos to process at once
$gpuIndices = @(0, 0)        # @(0, 0) = Two jobs on GPU 0. Use @(0, 1) for dual GPUs.

# --- END CONFIGURATION ---

# Ensure destination exists
if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }

Clear-Host
Write-Host "==========================================" -ForegroundColor Magenta
Write-Host "   PHASE 1: PARALLEL VIDEO PROCESSING     " -ForegroundColor Magenta
Write-Host "==========================================" -ForegroundColor Magenta

# Fetch Files for Phase 1
$filesPhase1 = Get-ChildItem -Path $sourceDir -Recurse | Where-Object { $videoExt -contains $_.Extension.ToLower() }

$activeJobs = @()
$jobCounter = 0

foreach ($file in $filesPhase1) {
    # 1. CLEANUP FINISHED JOBS
    $activeJobs = @($activeJobs | Where-Object { -not $_.HasExited })

    # 2. WAIT FOR A SLOT
    while ($activeJobs.Count -ge $maxConcurrentJobs) {
        Start-Sleep -Milliseconds 500
        $activeJobs = @($activeJobs | Where-Object { -not $_.HasExited })
    }

    # 3. SETUP PATHS
    $relativePath = $file.FullName.Substring($sourceDir.Length)
    if ($relativePath.StartsWith("\")) { $relativePath = $relativePath.Substring(1) }
    $relativePathWithoutExt = [System.IO.Path]::ChangeExtension($relativePath, ".mp4")
    $outputFile = Join-Path $destDir $relativePathWithoutExt
    $outputFolder = Split-Path $outputFile
    
    if (-not (Test-Path $outputFolder)) { New-Item -ItemType Directory -Path $outputFolder -Force | Out-Null }

    # CHECK EXISTING
    if (Test-Path $outputFile) {
        $existing = Get-Item $outputFile
        if ($existing.Length -gt 1024) {
            Write-Host "Skipping (Exists): $($file.Name)" -ForegroundColor DarkGray
            continue
        }
    }

    # 4. ASSIGN GPU
    $currentGpu = $gpuIndices[$jobCounter % $gpuIndices.Count]
    $jobCounter++

    Write-Host "Starting [$currentGpu]: $($file.Name)" -ForegroundColor Cyan

    # 5. PROBE INFO
    $audioCheck = ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 $file.FullName
    $hasAudio = -not [string]::IsNullOrWhiteSpace($audioCheck)
    $durationCheck = ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $file.FullName
    
    $isBrokenSingleFrame = $false
    if ([string]::IsNullOrWhiteSpace($durationCheck) -or $durationCheck.Trim() -eq "N/A") {
        $isBrokenSingleFrame = $true
    }

    # 6. BUILD ARGUMENTS (PHASE 1 STYLE)
    if ($gpuType -eq "nvidia") { 
        $videoCodec = "hevc_nvenc" 
        $videoBitrate = "5500k"
        $gpuArg = @("-gpu", "$currentGpu")
    }
    elseif ($gpuType -eq "amd") { 
        $videoCodec = "hevc_amf"; $videoBitrate = "5500k"; $gpuArg = @()
    }
    else { 
        $videoCodec = "libx265"; $videoBitrate = "3000k"; $gpuArg = @()
    }

    if ($isBrokenSingleFrame) {
        Write-Host "  -> [Rescue Mode] 1-Frame Loop..." -ForegroundColor Yellow
        $ffmpegArgs = @(
            "-f", "image2pipe", "-vcodec", "mjpeg", "-r", "25", "-loop", "1", 
            "-i", "`"$($file.FullName)`"", 
            "-map", "0:v:0", "-t", "5", 
            "-c:v", "libx264", "-pix_fmt", "yuv420p", 
            "-vf", "scale=ceil(iw/2)*2:ceil(ih/2)*2", 
            "`"$outputFile`""
        )
    }
    else {
        # Standard Mode (Force MP4 + Opus)
        $ffmpegArgs = @("-i", "`"$($file.FullName)`"")
        $ffmpegArgs += ("-map", "0:v:0")
        $ffmpegArgs += ("-c:v", "$videoCodec", "-b:v", "$videoBitrate")
        
        if ($gpuType -eq "nvidia") { $ffmpegArgs += $gpuArg }

        if ($hasAudio) {
            $ffmpegArgs += ("-map", "0:a:0", "-c:a", "libopus", "-b:a", "192k")
        }

        # NOTE: Phase 1 does NOT have the scale fix for standard videos, which is why it might fail on photos
        $ffmpegArgs += ("-pix_fmt", "yuv420p", "-c:s", "copy", "-c:d", "copy", "-map_metadata", "0", "-y", "`"$outputFile`"")
    }

    # 7. LAUNCH PROCESS
    $p = Start-Process -FilePath "ffmpeg" -ArgumentList $ffmpegArgs -NoNewWindow -PassThru
    $activeJobs += $p
}

# WAIT FOR PHASE 1 TO FINISH
Write-Host "Phase 1 Queue empty. Waiting for jobs to finish..." -ForegroundColor Cyan
$activeJobs | Wait-Process

# ---------------------------------------------------------

Write-Host "`n"
Write-Host "==========================================" -ForegroundColor Green
Write-Host "   PHASE 2: PHOTO / SAFE MODE PROCESSING  " -ForegroundColor Green
Write-Host "   (Catching files that failed Phase 1)   " -ForegroundColor Green
Write-Host "==========================================" -ForegroundColor Green

# Fetch Files for Phase 2
$filesPhase2 = @(Get-ChildItem -Path $sourceDir -Recurse | Where-Object { $videoExt -contains $_.Extension.ToLower() })
$maxSafeJobs = 1 # Force single thread for safety
$activeSafeJobs = @()
$videoIndex = 0

while (($videoIndex -lt $filesPhase2.Count) -or ($activeSafeJobs.Count -gt 0)) {
    
    # 1. CLEANUP & ERROR CHECKING
    foreach ($job in @($activeSafeJobs)) {
        if ($job.HasExited) {
            $activeSafeJobs = @($activeSafeJobs | Where-Object { $_.Id -ne $job.Id })
        }
    }

    # 2. START NEW JOBS
    while ($activeSafeJobs.Count -lt $maxSafeJobs -and $videoIndex -lt $filesPhase2.Count) {
        $file = $filesPhase2[$videoIndex]
        $videoIndex++

        # Path Setup (Same logic as Phase 1)
        $relativePath = $file.FullName.Substring($sourceDir.Length)
        if ($relativePath.StartsWith("\")) { $relativePath = $relativePath.Substring(1) }
        $relativePathWithoutExt = [System.IO.Path]::ChangeExtension($relativePath, ".mp4")
        $outputFile = Join-Path $destDir $relativePathWithoutExt
        $outputFolder = Split-Path $outputFile
        
        if (-not (Test-Path $outputFolder)) { New-Item -ItemType Directory -Path $outputFolder -Force | Out-Null }

        # --- KEY DIFFERENCE: SKIPPING ---
        # If Phase 1 successfully made the file (>1KB), Phase 2 skips it.
        if (Test-Path $outputFile) {
            $existingItem = Get-Item $outputFile
            if ($existingItem.Length -gt 1024) { continue }
        }

        Write-Host "Encoding (Safe Mode): $($file.Name)" -ForegroundColor Green

        # Probe Audio
        $audioCheck = ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 $file.FullName
        $hasAudio = -not [string]::IsNullOrWhiteSpace($audioCheck)

        # BUILD ARGUMENTS (PHASE 2 STYLE - INCLUDES SCALE FIX)
        # We add "scale..." to ensure width/height are even numbers (Fixes Photo/Odd-Res Crash)
        $ffmpegArgs = @(
            "-i", "`"$($file.FullName)`"",
            "-map", "0:v:0",
            "-c:v", "hevc_nvenc",
            "-b:v", "5500k",
            "-vf", "scale=ceil(iw/2)*2:ceil(ih/2)*2",  # <--- THE CRASH FIX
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
    $host.ui.RawUI.WindowTitle = "Phase 2 (Safe): $($videoIndex) / $($filesPhase2.Count)"
    Start-Sleep -Milliseconds 250
}

Write-Host "All Processing Complete!" -ForegroundColor Green