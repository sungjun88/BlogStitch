param([Parameter(Mandatory)][string]$ProjectPath)

$ErrorActionPreference = 'Stop'
$fullPath = [IO.Path]::GetFullPath($ProjectPath)
$folder = Split-Path -Parent $fullPath
$project = Get-Content -LiteralPath $fullPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($project.layout -and $project.facts) { Write-Output '이미 단일 .blog 형식입니다.'; return }
if (-not $project.layoutPath -or -not $project.factsPath) { throw '기존 프로젝트의 배치·확인 정보 경로가 없습니다.' }
function Resolve-ProjectPart([string]$name) {
  if ([IO.Path]::IsPathRooted($name)) { return [IO.Path]::GetFullPath($name) }
  return [IO.Path]::GetFullPath((Join-Path $folder $name))
}
$layout = Get-Content -LiteralPath (Resolve-ProjectPart $project.layoutPath) -Raw -Encoding UTF8 | ConvertFrom-Json
$facts = Get-Content -LiteralPath (Resolve-ProjectPart $project.factsPath) -Raw -Encoding UTF8 | ConvertFrom-Json
$backup = "$fullPath.legacy.json"
if (Test-Path -LiteralPath $backup) {
  if ((Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $fullPath -Algorithm SHA256).Hash) {
    throw "다른 내용의 백업 파일이 이미 있습니다: $backup"
  }
}
$converted = [ordered]@{
  schemaVersion = 2
  title = [string]$project.title
  manifestPath = [string]$project.manifestPath
  selectedPhotoFolder = if ($project.selectedPhotoFolder) { [string]$project.selectedPhotoFolder } else { 'SelectedPic' }
  layout = $layout
  facts = $facts
}
$json = ConvertTo-Json -InputObject $converted -Depth 20
$temp = "$fullPath.$([guid]::NewGuid().ToString('N')).tmp"
try {
  [IO.File]::WriteAllText($temp, $json, [Text.UTF8Encoding]::new($false))
  $check = Get-Content -LiteralPath $temp -Raw -Encoding UTF8 | ConvertFrom-Json
  if (-not $check.layout.groups -or -not $check.facts.facts) { throw '변환된 프로젝트 내용이 불완전합니다.' }
  [IO.File]::Replace($temp, $fullPath, $backup)
  Write-Output "변환 완료: $fullPath"
  Write-Output "기존 파일 백업: $backup"
} finally {
  if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
}
