$ErrorActionPreference = 'Stop'
$programFolder = $PSScriptRoot

if (-not (Test-Path -LiteralPath (Join-Path $programFolder '.git') -PathType Container)) {
  throw 'Git으로 설치한 프로그램 폴더가 아닙니다. README의 노트북 설치 절차를 확인하세요.'
}

Push-Location -LiteralPath $programFolder
try {
  $remotes = @(& git remote)
  if ($LASTEXITCODE -ne 0) { throw 'Git 원격 저장소 목록을 확인하지 못했습니다.' }
  if ($remotes -notcontains 'origin') {
    throw '원격 저장소(origin)가 설정되지 않았습니다. README의 원격 저장소 연결 절차를 확인하세요.'
  }
  $remote = & git remote get-url origin
  if ($LASTEXITCODE -ne 0) { throw '원격 저장소 주소를 확인하지 못했습니다.' }

  $branch = & git branch --show-current
  if ($LASTEXITCODE -ne 0 -or -not $branch) {
    throw '현재 브랜치를 확인할 수 없습니다. 브랜치를 선택한 뒤 다시 실행하세요.'
  }

  $changes = & git status --porcelain --untracked-files=no
  if ($LASTEXITCODE -ne 0) { throw '로컬 변경 상태를 확인하지 못했습니다.' }
  if ($changes) {
    throw '프로그램 파일에 저장되지 않은 변경이 있습니다. 변경을 커밋하거나 별도로 보관한 뒤 업데이트하세요.'
  }

  $upstream = & git for-each-ref '--format=%(upstream)' "refs/heads/$branch"
  if ($LASTEXITCODE -ne 0 -or -not $upstream) {
    throw '현재 브랜치의 추적 대상이 없습니다. 원격 브랜치를 연결한 뒤 다시 실행하세요.'
  }

  Write-Host "업데이트 확인: $remote ($branch)"
  & git pull --ff-only
  if ($LASTEXITCODE -ne 0) { throw '업데이트에 실패했습니다. 위 Git 메시지를 확인하세요.' }
  Write-Host '프로그램 업데이트가 완료되었습니다.'
} finally {
  Pop-Location
}
