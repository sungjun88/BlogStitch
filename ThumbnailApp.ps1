param([string]$InitialFolder = '')

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$settingsPath = Join-Path $PSScriptRoot 'TRAVEL_BLOG_SETTINGS.md'
$workerPath = Join-Path $PSScriptRoot 'New-Thumbnails.ps1'

function Read-Settings {
  $source = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8
  $size = [regex]::Match($source, '(?m)^- 긴 변\(px\):\s*(\d+)\s*$')
  $name = [regex]::Match($source, '(?m)^- 썸네일 폴더:\s*([\w-]+)\s*$')
  if (-not $size.Success -or -not $name.Success) { throw '설정 MD 파일의 썸네일 항목을 확인해 주세요.' }
  return [pscustomobject]@{ Size=[int]$size.Groups[1].Value; FolderName=$name.Groups[1].Value }
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'BlogStitch 썸네일 만들기'
$form.StartPosition = 'CenterScreen'
$form.ClientSize = New-Object System.Drawing.Size(650, 255)
$form.MinimumSize = New-Object System.Drawing.Size(550, 290)
$form.Font = New-Object System.Drawing.Font('Malgun Gothic', 10)

$title = New-Object System.Windows.Forms.Label
$title.Text = '사진·영상 폴더를 선택하세요'
$title.Location = New-Object System.Drawing.Point(20, 17)
$title.AutoSize = $true
$form.Controls.Add($title)

$folderInput = New-Object System.Windows.Forms.TextBox
$folderInput.Location = New-Object System.Drawing.Point(20, 47)
$folderInput.Size = New-Object System.Drawing.Size(500, 30)
$folderInput.Anchor = 'Top,Left,Right'
$folderInput.Text = $InitialFolder
$form.Controls.Add($folderInput)

$browse = New-Object System.Windows.Forms.Button
$browse.Text = '폴더 선택'
$browse.Location = New-Object System.Drawing.Point(530, 45)
$browse.Size = New-Object System.Drawing.Size(100, 34)
$browse.Anchor = 'Top,Right'
$browse.Add_Click({
  $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
  $dialog.Description = '여행 사진·영상 폴더 선택'
  if (Test-Path -LiteralPath $folderInput.Text -PathType Container) { $dialog.SelectedPath = $folderInput.Text }
  if ($dialog.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) { $folderInput.Text = $dialog.SelectedPath }
  $dialog.Dispose()
})
$form.Controls.Add($browse)

$sizeLabel = New-Object System.Windows.Forms.Label
$sizeLabel.Location = New-Object System.Drawing.Point(20, 92)
$sizeLabel.Size = New-Object System.Drawing.Size(460, 26)
$sizeLabel.Anchor = 'Top,Left,Right'
$form.Controls.Add($sizeLabel)

$editSettings = New-Object System.Windows.Forms.Button
$editSettings.Text = '설정 MD 열기'
$editSettings.Location = New-Object System.Drawing.Point(500, 88)
$editSettings.Size = New-Object System.Drawing.Size(130, 34)
$editSettings.Anchor = 'Top,Right'
$editSettings.Add_Click({ Start-Process -FilePath 'notepad.exe' -ArgumentList @($settingsPath) })
$form.Controls.Add($editSettings)

$progress = New-Object System.Windows.Forms.ProgressBar
$progress.Location = New-Object System.Drawing.Point(20, 137)
$progress.Size = New-Object System.Drawing.Size(610, 21)
$progress.Anchor = 'Top,Left,Right'
$form.Controls.Add($progress)

$status = New-Object System.Windows.Forms.Label
$status.Text = '썸네일은 원본 폴더 안의 별도 폴더에 저장됩니다. 원본은 변경하지 않습니다.'
$status.Location = New-Object System.Drawing.Point(20, 168)
$status.Size = New-Object System.Drawing.Size(610, 33)
$status.Anchor = 'Top,Left,Right'
$form.Controls.Add($status)

$create = New-Object System.Windows.Forms.Button
$create.Text = '썸네일 만들기'
$create.Location = New-Object System.Drawing.Point(480, 207)
$create.Size = New-Object System.Drawing.Size(150, 34)
$create.Anchor = 'Bottom,Right'
$form.Controls.Add($create)

$script:currentProcess = $null
$script:statusPath = $null
$script:startedAt = [DateTime]::MinValue
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 500

function Refresh-Settings {
  $settings = Read-Settings
  $sizeLabel.Text = "썸네일 긴 변: $($settings.Size)px  ·  설정 파일: TRAVEL_BLOG_SETTINGS.md"
  return $settings
}
try { $null = Refresh-Settings }
catch { $sizeLabel.Text = $_.Exception.Message }

$create.Add_Click({
  try {
    $settings = Refresh-Settings
    $folder = (Resolve-Path -LiteralPath $folderInput.Text).Path
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { throw '사진 폴더를 선택해 주세요.' }
    $script:statusPath = Join-Path (Join-Path $folder $settings.FolderName) 'progress.json'
    $script:startedAt = [DateTime]::UtcNow
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = 'powershell.exe'
    $startInfo.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $workerPath + '" -PhotoFolder "' + $folder + '" -SettingsPath "' + $settingsPath + '"'
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $script:currentProcess = [System.Diagnostics.Process]::Start($startInfo)
    $create.Enabled = $false
    $progress.Value = 0
    $status.Text = '사진 목록을 확인하는 중입니다...'
    $timer.Start()
  } catch {
    [System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '시작할 수 없음') | Out-Null
  }
})

$timer.Add_Tick({
  if ($script:statusPath -and (Test-Path -LiteralPath $script:statusPath)) {
    try {
      $file = Get-Item -LiteralPath $script:statusPath
      if ($file.LastWriteTimeUtc -ge $script:startedAt) {
        $state = Get-Content -LiteralPath $script:statusPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $progress.Maximum = [Math]::Max(1, [int]$state.total)
        $progress.Value = [Math]::Min($progress.Maximum, [int]$state.processed)
        $status.Text = "처리: $($state.processed)/$($state.total)  ·  실패: $($state.failed)"
        if ($state.state -eq 'complete') {
          $timer.Stop(); $create.Enabled = $true
          $status.Text = "완료: $($state.processed)개 파일 · 썸네일 실패 $($state.failed)개"
        } elseif ($state.state -eq 'failed') {
          $timer.Stop(); $create.Enabled = $true
          $status.Text = "실패: $($state.error)"
        }
      }
    } catch { }
  }
  if ($script:currentProcess -and $script:currentProcess.HasExited -and $timer.Enabled) {
    $timer.Stop(); $create.Enabled = $true
    if ($script:currentProcess.ExitCode -ne 0) { $status.Text = "작업이 중단됐습니다. 종료 코드: $($script:currentProcess.ExitCode)" }
  }
})

[void]$form.ShowDialog()
$timer.Dispose()
$form.Dispose()
