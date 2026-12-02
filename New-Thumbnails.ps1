param(
  [Parameter(Mandatory=$true)][string]$PhotoFolder,
  [string]$SettingsPath = ''
)

$ErrorActionPreference = 'Stop'
if (-not $SettingsPath) { $SettingsPath = Join-Path $PSScriptRoot 'TRAVEL_BLOG_SETTINGS.md' }
Add-Type -AssemblyName System.Drawing
$settingsText = Get-Content -LiteralPath $SettingsPath -Raw -Encoding UTF8
$sizeMatch = [regex]::Match($settingsText, '(?m)^- 긴 변\(px\):\s*(\d+)\s*$')
if (-not $sizeMatch.Success) { throw '설정 MD 파일에서 썸네일 긴 변(px)을 찾지 못했습니다.' }
$maxEdge = [int]$sizeMatch.Groups[1].Value
if ($maxEdge -lt 320 -or $maxEdge -gt 2048) { throw '썸네일 긴 변은 320~2048px이어야 합니다.' }
$folderMatch = [regex]::Match($settingsText, '(?m)^- 썸네일 폴더:\s*([\w-]+)\s*$')
if (-not $folderMatch.Success) { throw '설정 MD 파일에서 썸네일 폴더 이름을 찾지 못했습니다.' }
$root = (Resolve-Path -LiteralPath $PhotoFolder).Path.TrimEnd('\')
if (-not (Test-Path -LiteralPath $root -PathType Container)) { throw '사진 폴더가 아닙니다.' }
$outputRoot = Join-Path $root $folderMatch.Groups[1].Value
$imageOutput = Join-Path $outputRoot ([string]$maxEdge)
New-Item -ItemType Directory -Path $imageOutput -Force | Out-Null
$statusPath = Join-Path $outputRoot 'progress.json'
$manifestPath = Join-Path $outputRoot 'manifest.json'
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-JsonFile($path, $value) {
  $json = ConvertTo-Json -InputObject $value -Depth 7
  [System.IO.File]::WriteAllText($path, $json, $utf8)
}
function Read-Gps($image, [int]$refId, [int]$valueId) {
  $reference = $image.PropertyItems | Where-Object { $_.Id -eq $refId } | Select-Object -First 1
  $value = $image.PropertyItems | Where-Object { $_.Id -eq $valueId } | Select-Object -First 1
  if (-not $reference -or -not $value -or $value.Value.Length -lt 24) { return $null }
  $parts = @()
  foreach ($offset in @(0,8,16)) {
    $numerator = [BitConverter]::ToUInt32($value.Value, $offset)
    $denominator = [BitConverter]::ToUInt32($value.Value, $offset + 4)
    if ($denominator -eq 0) { return $null }
    $parts += $numerator / [double]$denominator
  }
  $decimal = $parts[0] + $parts[1] / 60 + $parts[2] / 3600
  if ([Text.Encoding]::ASCII.GetString($reference.Value).Trim([char]0) -in @('S','W')) { $decimal = -$decimal }
  return [Math]::Round($decimal, 7)
}

$supported = @('.jpg','.jpeg','.png','.bmp','.webp','.heic','.mp4','.mov','.m4v')
$videos = @('.mp4','.mov','.m4v')
$allFiles = @(Get-ChildItem -LiteralPath $root -Recurse -File | Where-Object {
  $_.FullName.StartsWith($outputRoot + '\', [StringComparison]::OrdinalIgnoreCase) -eq $false -and
  $supported -contains $_.Extension.ToLowerInvariant()
} | Sort-Object FullName)
$entries = New-Object System.Collections.ArrayList
$sha256 = [System.Security.Cryptography.SHA256]::Create()
$completed = 0
$failed = 0
Write-JsonFile $statusPath ([pscustomobject]@{ state='running'; total=$allFiles.Count; processed=0; failed=0; size=$maxEdge })
try {
  foreach ($file in $allFiles) {
    $relative = $file.FullName.Substring($root.Length + 1)
    $archivedForOtherContent = $relative.StartsWith('_other_content_used\', [StringComparison]::OrdinalIgnoreCase)
    # 선택 사진은 원본 폴더 바로 아래 또는 프로젝트 폴더 안의 SelectedPic에 둘 수 있습니다.
    $selectedForGroup = $relative -match '(^|\\)SelectedPic\\'
    $kind = if ($videos -contains $file.Extension.ToLowerInvariant()) { 'video' } else { 'photo' }
    $record = [ordered]@{ relativePath=$(if ($archivedForOtherContent -or $selectedForGroup) { $file.Name } else { $relative }); storedPath=$relative; archivedForOtherContent=$archivedForOtherContent; kind=$kind; bytes=$file.Length; modifiedAt=$file.LastWriteTimeUtc.ToString('o'); thumbnail=$null; width=$null; height=$null; exifDate=$null; gpsLatitude=$null; gpsLongitude=$null; error=$null }
    $image = $null; $bitmap = $null; $graphics = $null
    try {
      if ($kind -eq 'photo') {
        $image = [System.Drawing.Image]::FromFile($file.FullName)
        $record.width = $image.Width; $record.height = $image.Height
        $dateItem = $image.PropertyItems | Where-Object { $_.Id -eq 36867 } | Select-Object -First 1
        if ($dateItem) { $record.exifDate = [Text.Encoding]::ASCII.GetString($dateItem.Value).Trim([char]0) }
        $record.gpsLatitude = Read-Gps $image 1 2
        $record.gpsLongitude = Read-Gps $image 3 4
        $orientation = $image.PropertyItems | Where-Object { $_.Id -eq 0x112 } | Select-Object -First 1
        if ($orientation) {
          switch ([BitConverter]::ToUInt16($orientation.Value, 0)) {
            3 { $image.RotateFlip([System.Drawing.RotateFlipType]::Rotate180FlipNone) }
            6 { $image.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipNone) }
            8 { $image.RotateFlip([System.Drawing.RotateFlipType]::Rotate270FlipNone) }
          }
        }
        $hashBytes = $sha256.ComputeHash([Text.Encoding]::UTF8.GetBytes($relative + [char]0 + $file.Length + [char]0 + $file.LastWriteTimeUtc.Ticks))
        $hash = [BitConverter]::ToString($hashBytes).Replace('-', '').ToLowerInvariant()
        $name = $hash + '.jpg'
        $target = Join-Path $imageOutput $name
        if (-not (Test-Path -LiteralPath $target)) {
          $scale = [Math]::Min(1.0, $maxEdge / [double][Math]::Max($image.Width, $image.Height))
          $width = [Math]::Max(1, [int][Math]::Round($image.Width * $scale))
          $height = [Math]::Max(1, [int][Math]::Round($image.Height * $scale))
          $bitmap = New-Object System.Drawing.Bitmap($width, $height)
          $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
          $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
          $graphics.Clear([System.Drawing.Color]::White)
          $graphics.DrawImage($image, 0, 0, $width, $height)
          $bitmap.Save($target, [System.Drawing.Imaging.ImageFormat]::Jpeg)
        }
        $record.thumbnail = Join-Path ([string]$maxEdge) $name
      }
    } catch {
      $failed++
      $record.error = $_.Exception.Message
    } finally {
      if ($graphics) { $graphics.Dispose() }
      if ($bitmap) { $bitmap.Dispose() }
      if ($image) { $image.Dispose() }
    }
    [void]$entries.Add([pscustomobject]$record)
    $completed++
    Write-JsonFile $statusPath ([pscustomobject]@{ state='running'; total=$allFiles.Count; processed=$completed; failed=$failed; size=$maxEdge })
  }
  Write-JsonFile $manifestPath ([pscustomobject]@{ schemaVersion=1; sourceFolder=$root; thumbnailFolder=$outputRoot; size=$maxEdge; generatedAt=(Get-Date).ToUniversalTime().ToString('o'); files=@($entries.ToArray()) })
  Write-JsonFile $statusPath ([pscustomobject]@{ state='complete'; total=$allFiles.Count; processed=$completed; failed=$failed; size=$maxEdge; manifest=$manifestPath })
  Write-Output "완료: 사진·영상 ${completed}개, 썸네일 실패 ${failed}개, 크기 ${maxEdge}px"
  Write-Output "목록: $manifestPath"
} catch {
  Write-JsonFile $statusPath ([pscustomobject]@{ state='failed'; total=$allFiles.Count; processed=$completed; failed=$failed; size=$maxEdge; error=$_.Exception.Message })
  throw
} finally { $sha256.Dispose() }
