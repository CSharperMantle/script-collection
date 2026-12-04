param(
    [Parameter(Mandatory = $true,
        Position = 0,
        ValueFromPipeline = $true,
        ValueFromPipelineByPropertyName = $true)]
    [Alias("PSPath")]
    [ValidateNotNullOrEmpty()]
    [string]
    $Path,
    [uint32]
    $Parallelism = 0
)

if ($Parallelism -eq 0) {
    $Parallelism = [Environment]::ProcessorCount
}

$avif_path = Join-Path $Path 'avif'

if (-not (Test-Path -Path $avif_path -PathType Container)) {
    Write-Verbose "Creating directory: $avif_path"
    New-Item -ItemType Directory -Path $avif_path
}

$files = Get-ChildItem -Path $Path -File | Where-Object { $_.Extension -match '^\.(jpg|jpeg|png|gif|bmp|heic|heif|tif|tiff)$' }
$files_count = $files | Measure-Object | ForEach-Object { $_.Count }

# <https://learn.microsoft.com/en-us/powershell/scripting/learn/deep-dives/write-progress-across-multiple-threads?view=powershell-7.6>
# Create a hashtable for process.
# Keys should be ID's of the processes
$origin = @{}
$files | ForEach-Object { $origin.($_.BaseName) = @{} }

# Create synced hashtable
$sync = [System.Collections.Hashtable]::Synchronized($origin)

$job = $files | ForEach-Object -ThrottleLimit $Parallelism -AsJob -Parallel {
    $f = $_
    $out_path = Join-Path $using:avif_path "$($f.BaseName).avif"

    $sync_copy = $Using:sync
    $process = $sync_copy.$($f.BaseName)

    $process.BaseName = $f.BaseName
    $process.Completed = $false

    if (Test-Path $out_path) {
        ffmpeg.exe -v error -y -i $out_path -frames:v 1 -f null -
        if ($LASTEXITCODE -eq 0) {
            Write-Warning "$($f.Name): Already exists and valid; skipping"
            $process.Completed = $true
            return
        }
        Write-Warning "$($f.Name): Already exists but failed to decode; overwriting"
        Remove-Item $out_path -Force
    }

    ffmpeg.exe -hide_banner -loglevel error `
        -y -i $f.FullName `
        -frames:v 1 -c:v libaom-av1 -crf 28 -still-picture 1 `
        -cpu-used 4 -tiles 4x1 -row-mt 1 `
        $out_path
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $out_path)) {
        Write-Warning "$($f.Name): Failed to convert"
    }
    else {
        ffmpeg.exe -v error -y -i $out_path -frames:v 1 -f null -
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "$($f.Name): Failed to decode after conversion"
            Remove-Item $out_path -Force
        }
    }
    $process.Completed = $true
}

while ($job.State -eq 'Running') {
    $done_count = $sync.Values | Where-Object { $_.Completed -eq $true } | Measure-Object | ForEach-Object { $_.Count }
    Write-Progress -Activity "Running" -Status "$done_count of $files_count" -PercentComplete $($done_count / $files_count * 100)

    # Wait to refresh to not overload gui
    Start-Sleep -Seconds 0.1
}
