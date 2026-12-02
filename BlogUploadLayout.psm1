Set-StrictMode -Version Latest

function ConvertTo-BlogHashtable {
  param($Value)
  if ($null -eq $Value) { return $null }
  if ($Value -is [pscustomobject]) {
    $map = @{}
    foreach ($property in $Value.PSObject.Properties) { $map[$property.Name] = ConvertTo-BlogHashtable $property.Value }
    return $map
  }
  if ($Value -is [array]) {
    $items = @()
    foreach ($item in $Value) { $items += ,(ConvertTo-BlogHashtable $item) }
    return ,$items
  }
  return $Value
}

function Read-BlogUploadLayout {
  param([string]$Path, [Parameter(Mandatory)][string]$ManifestPath, $LayoutData)
  if ($null -ne $LayoutData) { $layout = ConvertTo-BlogHashtable $LayoutData }
  elseif ($Path) { $layout = ConvertTo-BlogHashtable (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json) }
  else { throw '배치 파일 또는 배치 데이터를 지정하세요.' }
  $manifest = ConvertTo-BlogHashtable (Get-Content -LiteralPath $ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json)
  if ($layout.version -ne 1 -or -not $layout.groups) { throw '업로드 배치 파일 형식을 확인해 주세요.' }
  if ([IO.Path]::GetFullPath($layout.sourceFolder).TrimEnd('\') -ne [IO.Path]::GetFullPath($manifest.sourceFolder).TrimEnd('\')) {
    throw '배치 파일과 사진 목록의 원본 폴더가 다릅니다.'
  }
  $known = @{}
  foreach ($entry in $manifest.files) {
    if ($entry.kind -eq 'photo') { $known[$entry.relativePath] = $entry }
  }
  $seenGroups = @{}
  $seenPhotos = @{}
  foreach ($group in $layout.groups) {
    if ($group.id -notmatch '^[a-zA-Z0-9_-]+$' -or $seenGroups.ContainsKey($group.id)) { throw "그룹 ID가 올바르지 않습니다: $($group.id)" }
    $seenGroups[$group.id] = $true
    foreach ($name in $group.photos) {
      if (-not $known.ContainsKey($name)) { throw "사진 목록에 없는 파일입니다: $name" }
      if ($seenPhotos.ContainsKey($name)) { throw "사진이 두 그룹에 중복됐습니다: $name" }
      $seenPhotos[$name] = $true
    }
  }
  if (-not $layout.ContainsKey('otherContentUsed')) { $layout.otherContentUsed = @() }
  $seenOther = @{}
  foreach ($record in $layout.otherContentUsed) {
    $name = [string]$record.name
    if (-not $known.ContainsKey($name) -or $seenPhotos.ContainsKey($name) -or $seenOther.ContainsKey($name)) {
      throw "다른 콘텐츠 사용 기록의 사진이 잘못됐습니다: $name"
    }
    $expected = '_other_content_used\' + $name
    if ($record.storedPath -notin @($name, $expected)) { throw "보관 경로가 올바르지 않습니다: $name" }
    $seenOther[$name] = $true
  }
  return [pscustomobject]@{ Layout=$layout; Manifest=$manifest; PhotoMap=$known }
}

function Move-BlogPhotoToOtherContent {
  param([Parameter(Mandatory)][string]$SourceFolder, [Parameter(Mandatory)][string]$PhotoName)
  if ($PhotoName -notmatch '^[^\/]+\.(jpg|jpeg|png|bmp|webp)$') { throw '사진 파일명이 올바르지 않습니다.' }
  $root = [IO.Path]::GetFullPath($SourceFolder).TrimEnd('\')
  $source = Join-Path $root $PhotoName
  $archive = Join-Path $root '_other_content_used'
  $target = Join-Path $archive $PhotoName
  if (-not [IO.File]::Exists($source)) { throw "원본 사진이 없습니다: $PhotoName" }
  if ([IO.File]::Exists($target)) { throw "보관 폴더에 같은 이름의 사진이 있습니다: $PhotoName" }
  [IO.Directory]::CreateDirectory($archive) | Out-Null
  [IO.File]::Move($source, $target)
  return '_other_content_used\' + $PhotoName
}

function Restore-BlogPhotoFromOtherContent {
  param([Parameter(Mandatory)][string]$SourceFolder, [Parameter(Mandatory)][string]$PhotoName)
  if ($PhotoName -notmatch '^[^\/]+\.(jpg|jpeg|png|bmp|webp)$') { throw '사진 파일명이 올바르지 않습니다.' }
  $root = [IO.Path]::GetFullPath($SourceFolder).TrimEnd('\')
  $source = Join-Path (Join-Path $root '_other_content_used') $PhotoName
  $target = Join-Path $root $PhotoName
  if (-not [IO.File]::Exists($source)) { throw "보관된 사진이 없습니다: $PhotoName" }
  if ([IO.File]::Exists($target)) { throw "원본 폴더에 같은 이름의 사진이 있습니다: $PhotoName" }
  [IO.File]::Move($source, $target)
}

function Save-BlogUploadLayout {
  param([Parameter(Mandatory)][hashtable]$Layout, [Parameter(Mandatory)][string]$Path)
  $json = ConvertTo-Json -InputObject $Layout -Depth 12
  $tmp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
  $backup = "$Path.$([guid]::NewGuid().ToString('N')).bak"
  try {
    [IO.File]::WriteAllText($tmp, $json, [Text.UTF8Encoding]::new($false))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, $backup) }
    else { [IO.File]::Move($tmp, $Path) }
  } finally {
    if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
    if ([IO.File]::Exists($backup)) { [IO.File]::Delete($backup) }
  }
}

function Export-BlogUploadGroup {
  param(
    [Parameter(Mandatory)][hashtable]$Layout,
    [Parameter(Mandatory)][hashtable]$Group,
    [string]$SelectedPhotoRoot = '',
    [int64]$MaxBytes = 50MB
  )
  if ($Group.photos.Count -eq 0) { throw '빈 그룹은 내보낼 수 없습니다.' }
  $originals = @()
  $total = [int64]0
  if ([string]::IsNullOrWhiteSpace($SelectedPhotoRoot)) { $SelectedPhotoRoot = Join-Path $Layout.sourceFolder 'SelectedPic' }
  $selectedRoot = [IO.Path]::GetFullPath($SelectedPhotoRoot)
  $selectedFolder = [IO.Path]::GetFullPath((Join-Path $selectedRoot $Group.id))
  foreach ($name in $Group.photos) {
    if ($name -notmatch '^[^\\/]+\.(jpg|jpeg|png|bmp|webp)$') { throw "올바르지 않은 사진 파일명입니다: $name" }
    $selected = Join-Path $selectedFolder $name
    $source = if ([IO.File]::Exists($selected)) { $selected } else { Join-Path $Layout.sourceFolder $name }
    $file = Get-Item -LiteralPath $source -ErrorAction Stop
    $originals += $file
    $total += $file.Length
  }
  if ($total -gt $MaxBytes) { throw "이 그룹은 $([math]::Round($total / 1MB, 1))MB입니다. 50MB 이하로 나눠 주세요." }
  $folder = if ([IO.Directory]::Exists($selectedFolder)) { $selectedFolder } else { [IO.Path]::GetFullPath($Layout.sourceFolder) }
  return [pscustomobject]@{ Paths=[string[]]@($originals | ForEach-Object { $_.FullName }); Folder=$folder; TotalBytes=$total }
}

Export-ModuleMember -Function Read-BlogUploadLayout, Save-BlogUploadLayout, Export-BlogUploadGroup, Move-BlogPhotoToOtherContent, Restore-BlogPhotoFromOtherContent
