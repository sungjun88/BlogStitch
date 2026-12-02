param(
  [string]$ProjectPath = '',
  [string]$SmokeTestPath = '',
  [switch]$SmokeTestSmall
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class BlogListViewSpacing {
  [DllImport("user32.dll", ExactSpelling = true)]
  private static extern IntPtr SendMessageW(IntPtr handle, uint message, IntPtr wParam, IntPtr lParam);

  public static void SetIconSpacing(IntPtr handle, int width, int height) {
    int spacing = (height << 16) | (width & 0xffff);
    SendMessageW(handle, 0x1035, IntPtr.Zero, new IntPtr(spacing));
  }
}
'@
Import-Module (Join-Path $PSScriptRoot 'BlogUploadLayout.psm1') -Force
[Windows.Forms.Application]::EnableVisualStyles()

$script:thumbs = @{}
$script:photoImageSize = [Drawing.Size]::new(180, 140)

function Resolve-ProjectFilePath([string]$ProjectFile, [string]$RelativePath, [string]$PropertyName) {
  if ([string]::IsNullOrWhiteSpace($RelativePath)) { throw "프로젝트 JSON에 '$PropertyName' 항목이 없습니다." }
  if ([IO.Path]::IsPathRooted($RelativePath)) { return [IO.Path]::GetFullPath($RelativePath) }
  return [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $ProjectFile) $RelativePath))
}

function Find-InitialProjectPath([string]$RequestedPath) {
  if (-not [string]::IsNullOrWhiteSpace($RequestedPath)) { return $RequestedPath }
  $dialog = [Windows.Forms.OpenFileDialog]::new()
  try {
    $dialog.Title = '블로그 프로젝트 열기'
    $dialog.Filter = '블로그 프로젝트 (*.blog;project.json)|*.blog;project.json|모든 파일 (*.*)|*.*'
    if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return $null }
    return $dialog.FileName
  } finally { $dialog.Dispose() }
}

function Load-BlogProjectData([string]$ProjectFile) {
  $fullProjectPath = [IO.Path]::GetFullPath($ProjectFile)
  if (-not (Test-Path -LiteralPath $fullProjectPath -PathType Leaf)) { throw "프로젝트 파일을 찾을 수 없습니다: $fullProjectPath" }
  $project = Get-Content -LiteralPath $fullProjectPath -Raw -Encoding UTF8 | ConvertFrom-Json
  $manifestPath = Resolve-ProjectFilePath $fullProjectPath ([string]$project.manifestPath) 'manifestPath'
  if (-not (Test-Path -LiteralPath $manifestPath)) { throw "사진 목록 파일을 찾을 수 없습니다: $manifestPath" }
  $inlineProject = ($null -ne $project.layout -and $null -ne $project.facts)
  if ($inlineProject) {
    $loadedData = Read-BlogUploadLayout -LayoutData $project.layout -ManifestPath $manifestPath
    $factsData = $project.facts
  } else {
    $layoutPath = Resolve-ProjectFilePath $fullProjectPath ([string]$project.layoutPath) 'layoutPath'
    $factsPath = Resolve-ProjectFilePath $fullProjectPath ([string]$project.factsPath) 'factsPath'
    if (-not (Test-Path -LiteralPath $layoutPath)) { throw "배치 파일을 찾을 수 없습니다: $layoutPath" }
    if (-not (Test-Path -LiteralPath $factsPath)) { throw "확인 정보 파일을 찾을 수 없습니다: $factsPath" }
    $loadedData = Read-BlogUploadLayout -Path $layoutPath -ManifestPath $manifestPath
    $factsData = Get-Content -LiteralPath $factsPath -Raw -Encoding UTF8 | ConvertFrom-Json
  }

  $script:projectPath = $fullProjectPath
  $script:project = $project
  $script:manifestPath = $manifestPath
  $script:reviewFolder = Split-Path -Parent $fullProjectPath
  $script:data = $loadedData
  $script:layout = $script:data.Layout
  $projectFolder = Split-Path -Parent $fullProjectPath
  $selectedPhotoFolder = if ($project.selectedPhotoFolder) { [string]$project.selectedPhotoFolder } else { 'SelectedPic' }
  $selectedPhotoRoot = Resolve-ProjectFilePath $fullProjectPath $selectedPhotoFolder 'selectedPhotoFolder'
  if (-not $selectedPhotoRoot.StartsWith($projectFolder.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw "selectedPhotoFolder는 프로젝트 폴더 안에 있어야 합니다: $selectedPhotoFolder"
  }
  $script:selectedPhotoRoot = $selectedPhotoRoot
  $script:layout.otherContentUsed = @()
  $script:photoMap = $script:data.PhotoMap
  $script:factsData = $factsData
  $script:factMap = @{}
  foreach ($fact in $script:factsData.facts) { $script:factMap[[string]$fact.id] = $fact }
  $script:legacyContentMap = @{}
  $legacyPostPath = if ($project.legacyPostPath) { Resolve-ProjectFilePath $fullProjectPath ([string]$project.legacyPostPath) 'legacyPostPath' } else { Join-Path $script:reviewFolder 'post.json' }
  if (Test-Path -LiteralPath $legacyPostPath) {
    $legacyPost = Get-Content -LiteralPath $legacyPostPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($group in $legacyPost.groups) { $script:legacyContentMap[[string]$group.id] = $group }
  }
}

$initialProjectPath = Find-InitialProjectPath $ProjectPath
if (-not $initialProjectPath) { return }
Load-BlogProjectData $initialProjectPath
$script:legacyGroupIds = @{
  monorail = 'map_walk'; pine = 'pine_garden'; autumn = 'autumn_color'; pond = 'pond_cafe'
}
$script:mouseStart = [Drawing.Point]::Empty
$script:groupDragIndex = -1
$script:rendering = $false
$script:loadingReview = $false
$script:reviewDirty = $false
$script:factsDirty = $false
$script:startupLayoutTimer = $null

$form = [Windows.Forms.Form]::new()
$form.Text = "BlogStitch · $($script:project.title)"
$form.StartPosition = 'CenterScreen'
$form.ClientSize = [Drawing.Size]::new(1230, 760)
$form.MinimumSize = [Drawing.Size]::new(930, 600)
$form.Font = [Drawing.Font]::new('Malgun Gothic', 10)
$form.WindowState = 'Maximized'

# 화면의 큰 구역은 좌표 대신 자동 레이아웃으로 관리합니다.
# 위에서부터 본문(그룹/사진)과 하단(상태/저장)으로 나뉘며, 창 크기에 맞춰 자동으로 늘어납니다.
$rootLayout = [Windows.Forms.TableLayoutPanel]::new()
$rootLayout.Dock = 'Fill'
$rootLayout.Padding = [Windows.Forms.Padding]::new(20, 20, 20, 14)
$rootLayout.ColumnCount = 1
$rootLayout.RowCount = 2
[void]$rootLayout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Percent, 100))
[void]$rootLayout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Percent, 100))
[void]$rootLayout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Absolute, 48))
$form.Controls.Add($rootLayout)

$mainSplit = [Windows.Forms.SplitContainer]::new()
$mainSplit.Dock = 'Fill'
$mainSplit.Orientation = 'Vertical'
$mainSplit.SplitterWidth = 6
$rootLayout.Controls.Add($mainSplit, 0, 0)

# $header = [Windows.Forms.Label]::new()
# $header.Text = '사진 그룹을 정리하고 네이버 편집창에 끌어 놓으세요'
# $header.Font = [Drawing.Font]::new('Malgun Gothic', 16, [Drawing.FontStyle]::Bold)
# $header.SetBounds(20, 14, 1160, 38)
# $header.Anchor = 'Top,Left,Right'
# $form.Controls.Add($header)

# $hint = [Windows.Forms.Label]::new()
# $hint.Text = '왼쪽: 그룹 순서 변경 · 오른쪽: 사진 순서 변경 · 사진을 왼쪽 그룹으로 끌면 그룹 이동 · 그룹을 네이버 글쓰기 창으로 끌면 사진 일괄 업로드'
# $hint.SetBounds(20, 55, 1180, 43)
# $hint.Anchor = 'Top,Left,Right'
# $form.Controls.Add($hint)

$leftPanel = [Windows.Forms.Panel]::new()
$leftPanel.Dock = 'Fill'
$mainSplit.Panel1.Controls.Add($leftPanel)

$rightPanel = [Windows.Forms.Panel]::new()
$rightPanel.Dock = 'Fill'
$mainSplit.Panel2.Controls.Add($rightPanel)

$rightSplit = [Windows.Forms.SplitContainer]::new()
$rightSplit.Dock = 'Fill'
$rightSplit.Orientation = 'Horizontal'
$rightSplit.SplitterWidth = 6
$rightPanel.Controls.Add($rightSplit)

$leftTitle = [Windows.Forms.Label]::new()
$leftTitle.Text = '업로드 그룹'
$leftTitle.Font = [Drawing.Font]::new('Malgun Gothic', 12, [Drawing.FontStyle]::Bold)
$leftTitle.SetBounds(8, 6, 270, 28)
$leftPanel.Controls.Add($leftTitle)

$groupToolTip = [Windows.Forms.ToolTip]::new()
$groupToolTip.AutoPopDelay = 7000
$groupToolTip.InitialDelay = 500
$groupToolTip.ReshowDelay = 100

$groupList = [Windows.Forms.ListBox]::new()
$groupList.DrawMode = 'OwnerDrawFixed'
$groupList.ItemHeight = 92
$groupList.AllowDrop = $true
$groupList.IntegralHeight = $false
$groupList.SetBounds(8, 38, 350, 425)
$groupList.Anchor = 'Top,Bottom,Left,Right'
$leftPanel.Controls.Add($groupList)

$addGroup = [Windows.Forms.Button]::new()
$addGroup.Text = '+'
$addGroup.Font = [Drawing.Font]::new('Malgun Gothic', 12, [Drawing.FontStyle]::Bold)
$addGroup.SetBounds(292, 4, 30, 30)
$addGroup.Anchor = 'Top,Right'
$leftPanel.Controls.Add($addGroup)

$deleteGroup = [Windows.Forms.Button]::new()
$deleteGroup.Text = '−'
$deleteGroup.Font = [Drawing.Font]::new('Malgun Gothic', 12, [Drawing.FontStyle]::Bold)
$deleteGroup.SetBounds(328, 4, 30, 30)
$deleteGroup.Anchor = 'Top,Right'
$leftPanel.Controls.Add($deleteGroup)
$groupToolTip.SetToolTip($deleteGroup, "그룹 삭제`n그룹 안의 사진은 미선택 사진으로 돌아갑니다.")

# $groupTip = [Windows.Forms.Label]::new()
# $groupTip.Text = '그룹 카드를 끌어 순서를 바꿉니다. 편집창으로 끌 때는 원본 복사본이 전달됩니다.'
# $groupTip.SetBounds(8, 515, 350, 34)
# $groupTip.Anchor = 'Bottom,Left,Right'
# $leftPanel.Controls.Add($groupTip)

$rightTitle = [Windows.Forms.Label]::new()
$rightTitle.Text = '그룹 안의 사진'
$rightTitle.Font = [Drawing.Font]::new('Malgun Gothic', 12, [Drawing.FontStyle]::Bold)
$rightTitle.SetBounds(12, 6, 550, 28)
$rightTitle.Anchor = 'Top,Left,Right'
$rightSplit.Panel1.Controls.Add($rightTitle)

$photoList = [Windows.Forms.ListView]::new()
$photoList.View = 'LargeIcon'
$photoList.MultiSelect = $true
$photoList.HideSelection = $false
$photoList.AllowDrop = $true
$photoList.SetBounds(12, 38, 775, 425)
$photoList.Anchor = 'Top,Bottom,Left,Right'
$images = [Windows.Forms.ImageList]::new()
$images.ImageSize = $script:photoImageSize
$images.ColorDepth = 'Depth32Bit'
$photoList.LargeImageList = $images
$rightSplit.Panel1.Controls.Add($photoList)

$availableTitle = [Windows.Forms.Label]::new()
$availableTitle.Text = '미선택 사진'
$availableTitle.Font = [Drawing.Font]::new('Malgun Gothic', 12, [Drawing.FontStyle]::Bold)
$rightSplit.Panel1.Controls.Add($availableTitle)

$availableList = [Windows.Forms.ListView]::new()
$availableList.View = 'LargeIcon'
$availableList.MultiSelect = $true
$availableList.HideSelection = $false
$availableList.AllowDrop = $true
$availableList.LargeImageList = $images
$rightSplit.Panel1.Controls.Add($availableList)

$availableOpenFolder = [Windows.Forms.Button]::new()
$availableOpenFolder.Text = '📁'
$availableOpenFolder.Font = [Drawing.Font]::new('Segoe UI Emoji', 12)
$availableOpenFolder.SetBounds(0, 4, 32, 30)
$rightSplit.Panel1.Controls.Add($availableOpenFolder)

$addAvailablePhoto = [Windows.Forms.Button]::new()
$addAvailablePhoto.Text = '+'
$addAvailablePhoto.Font = [Drawing.Font]::new('Malgun Gothic', 12, [Drawing.FontStyle]::Bold)
$addAvailablePhoto.SetBounds(0, 4, 32, 30)
$rightSplit.Panel1.Controls.Add($addAvailablePhoto)

$deleteAvailablePhoto = [Windows.Forms.Button]::new()
$deleteAvailablePhoto.Text = '−'
$deleteAvailablePhoto.Font = [Drawing.Font]::new('Malgun Gothic', 12, [Drawing.FontStyle]::Bold)
$deleteAvailablePhoto.SetBounds(0, 4, 32, 30)
$rightSplit.Panel1.Controls.Add($deleteAvailablePhoto)

$availableToolTip = [Windows.Forms.ToolTip]::new()
$availableToolTip.SetToolTip($availableOpenFolder, '미선택 사진 폴더 열기')
$availableToolTip.SetToolTip($addAvailablePhoto, '사진을 미선택 사진 폴더에 복사')
$availableToolTip.SetToolTip($deleteAvailablePhoto, '선택한 미선택 사진 삭제')

$reviewTabs = [Windows.Forms.TabControl]::new()
$reviewTabs.Font = [Drawing.Font]::new('Malgun Gothic', 11, [Drawing.FontStyle]::Bold)
$reviewTabs.SizeMode = 'Fixed'
$reviewTabs.ItemSize = [Drawing.Size]::new(120, 36)
$draftTab = [Windows.Forms.TabPage]::new('본문 초안')
$factsTab = [Windows.Forms.TabPage]::new('확인 정보')
$draftBox = [Windows.Forms.TextBox]::new()
$draftBox.Multiline = $true
$draftBox.ScrollBars = 'Vertical'
$draftBox.AcceptsReturn = $true
$draftBox.Dock = 'Fill'
$draftBox.BorderStyle = 'FixedSingle'
$draftBox.Font = [Drawing.Font]::new('Malgun Gothic', 15)
$draftTab.Controls.Add($draftBox)
$factsBox = [Windows.Forms.TextBox]::new()
$factsBox.Multiline = $true
$factsBox.ScrollBars = 'Vertical'
$factsBox.ReadOnly = $true
$factsBox.Font = [Drawing.Font]::new('Malgun Gothic', 11)
$factsGrid = [Windows.Forms.DataGridView]::new()
$factsGrid.Dock = 'Fill'
$factsGrid.ReadOnly = $false
$factsGrid.AllowUserToAddRows = $false
$factsGrid.AllowUserToDeleteRows = $false
$factsGrid.AllowUserToResizeRows = $false
$factsGrid.RowHeadersVisible = $false
$factsGrid.SelectionMode = 'CellSelect'
$factsGrid.MultiSelect = $false
$factsGrid.AutoSizeRowsMode = 'AllCells'
$factsGrid.AutoSizeColumnsMode = 'None'
$factsGrid.ColumnHeadersHeightSizeMode = 'AutoSize'
$factsGrid.DefaultCellStyle.WrapMode = 'True'
$factsGrid.DefaultCellStyle.Font = [Drawing.Font]::new('Malgun Gothic', 11)
$factsGrid.ColumnHeadersDefaultCellStyle.Font = [Drawing.Font]::new('Malgun Gothic', 11, [Drawing.FontStyle]::Bold)
$factsGrid.Columns.Add('label', '항목') | Out-Null
$factsGrid.Columns.Add('value', '내용') | Out-Null
$factsGrid.Columns.Add('condition', '조건') | Out-Null
$sourcesColumn = [Windows.Forms.DataGridViewLinkColumn]::new()
$sourcesColumn.Name = 'sources'
$sourcesColumn.HeaderText = '출처'
$sourcesColumn.TrackVisitedState = $true
$sourcesColumn.UseColumnTextForLinkValue = $false
[void]$factsGrid.Columns.Add($sourcesColumn)
$factsGrid.Columns['label'].Width = 130
$factsGrid.Columns['value'].AutoSizeMode = 'Fill'
$factsGrid.Columns['value'].MinimumWidth = 180
$factsGrid.Columns['condition'].Width = 220
$factsGrid.Columns['sources'].Width = 240
foreach ($columnName in @('label', 'value', 'condition', 'sources')) {
  $factsGrid.Columns[$columnName].DefaultCellStyle.WrapMode = 'True'
  $factsGrid.Columns[$columnName].DefaultCellStyle.Alignment = 'TopLeft'
}
$factsTab.Controls.Add($factsGrid)
[void]$reviewTabs.TabPages.Add($draftTab)
[void]$reviewTabs.TabPages.Add($factsTab)
$rightSplit.Panel2.Controls.Add($reviewTabs)

$openFolder = [Windows.Forms.Button]::new()
$openFolder.Text = '📁'
$openFolder.Font = [Drawing.Font]::new('Segoe UI Emoji', 12)
$openFolder.SetBounds(265, 4, 32, 30)
$openFolder.Anchor = 'Top,Left'
$rightSplit.Panel1.Controls.Add($openFolder)
$photoToolTip = [Windows.Forms.ToolTip]::new()
$photoToolTip.SetToolTip($openFolder, '선택 사진 그룹 폴더 열기')

# $photoTip = [Windows.Forms.Label]::new()
# $photoTip.Text = '사진을 끌어 순서를 바꾸거나 왼쪽의 다른 그룹으로 옮기세요.'
# $photoTip.SetBounds(12, 515, 755, 30)
# $photoTip.Anchor = 'Bottom,Left,Right'
# $rightPanel.Controls.Add($photoTip)

function Layout-LeftPanel {
  $width = $leftPanel.ClientSize.Width
  $height = $leftPanel.ClientSize.Height
  if ($height -lt 120 -or $width -lt 120) { return }
  $leftTitle.Width = [math]::Max(80, $width - 90)
  $addGroup.Left = [math]::Max(8, $width - 70)
  $deleteGroup.Left = [math]::Max(43, $width - 35)
  $groupList.Width = [math]::Max(100, $width - 16)
  $groupList.Height = [math]::Max(100, $height - $groupList.Top - 8)
}

function Layout-RightPanel {
  $photoWidth = $rightSplit.Panel1.ClientSize.Width
  $photoHeight = $rightSplit.Panel1.ClientSize.Height
  $reviewWidth = $rightSplit.Panel2.ClientSize.Width
  $reviewHeight = $rightSplit.Panel2.ClientSize.Height
  if ($photoWidth -lt 300 -or $photoHeight -lt 100 -or $reviewWidth -lt 300 -or $reviewHeight -lt 80) { return }
  $half = [int]($photoWidth / 2)
  $rightTitle.SetBounds(12, 6, $half - 58, 28)
  $openFolder.SetBounds($half - 42, 4, 32, 30)
  $availableTitle.SetBounds($half + 6, 6, $half - 120, 28)
  $availableOpenFolder.SetBounds($photoWidth - 114, 4, 32, 30)
  $addAvailablePhoto.SetBounds($photoWidth - 78, 4, 32, 30)
  $deleteAvailablePhoto.SetBounds($photoWidth - 42, 4, 32, 30)
  $photoList.SetBounds(12, 38, $half - 18, [math]::Max(50, $photoHeight - 46))
  $availableList.SetBounds($half + 6, 38, $photoWidth - $half - 18, [math]::Max(50, $photoHeight - 46))

  $reviewTabs.SetBounds(12, 0, $reviewWidth - 24, [math]::Max(45, $reviewHeight - 4))
}

$leftPanel.Add_Resize({ Layout-LeftPanel })
$rightPanel.Add_Resize({ Layout-RightPanel })
$rightSplit.Panel1.Add_Resize({ Layout-RightPanel })
$rightSplit.Panel2.Add_Resize({ Layout-RightPanel })
$rightSplit.Add_SplitterMoved({ Layout-RightPanel })

$footerLayout = [Windows.Forms.TableLayoutPanel]::new()
$footerLayout.Dock = 'Fill'
$footerLayout.ColumnCount = 4
$footerLayout.RowCount = 1
[void]$footerLayout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Percent, 100))
[void]$footerLayout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Absolute, 130))
[void]$footerLayout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Absolute, 130))
[void]$footerLayout.ColumnStyles.Add([Windows.Forms.ColumnStyle]::new([Windows.Forms.SizeType]::Absolute, 145))
[void]$footerLayout.RowStyles.Add([Windows.Forms.RowStyle]::new([Windows.Forms.SizeType]::Percent, 100))
$rootLayout.Controls.Add($footerLayout, 0, 1)

$status = [Windows.Forms.Label]::new()
$status.Text = '준비 완료'
$status.Dock = 'Fill'
$status.TextAlign = [Drawing.ContentAlignment]::MiddleLeft
$footerLayout.Controls.Add($status, 0, 0)

$openProjectButton = [Windows.Forms.Button]::new()
$openProjectButton.Text = '프로젝트 열기'
$openProjectButton.Dock = 'Fill'
$openProjectButton.Margin = [Windows.Forms.Padding]::new(0, 5, 10, 5)
$footerLayout.Controls.Add($openProjectButton, 1, 0)

$rescanButton = [Windows.Forms.Button]::new()
$rescanButton.Text = '사진 재검색'
$rescanButton.Dock = 'Fill'
$rescanButton.Margin = [Windows.Forms.Padding]::new(0, 5, 10, 5)
$footerLayout.Controls.Add($rescanButton, 2, 0)

$saveButton = [Windows.Forms.Button]::new()
$saveButton.Text = '배치 저장'
$saveButton.Dock = 'Fill'
$saveButton.Margin = [Windows.Forms.Padding]::new(0, 5, 0, 5)
$footerLayout.Controls.Add($saveButton, 3, 0)

function Initialize-SplitContainers {
  $mainAvailable = [math]::Max(0, $mainSplit.ClientSize.Width - $mainSplit.SplitterWidth)
  if ($mainAvailable -lt 80 -or $rightSplit.ClientSize.Height -lt 80) { return }
  $mainLeftMinimum = [math]::Max(25, [math]::Min(260, [int]($mainAvailable * 0.4)))
  $mainRightMinimum = [math]::Max(25, [math]::Min(360, $mainAvailable - $mainLeftMinimum))
  $mainMaximum = $mainAvailable - $mainRightMinimum
  if ($mainMaximum -lt $mainLeftMinimum) { return }
  $mainPreferred = [math]::Max(280, [int]($mainAvailable * 0.18))
  $mainDistance = [math]::Max($mainLeftMinimum, [math]::Min($mainPreferred, $mainMaximum))
  $mainSplit.SplitterDistance = $mainDistance
  $mainSplit.Panel1MinSize = $mainLeftMinimum
  $mainSplit.Panel2MinSize = $mainRightMinimum

  $rightAvailable = [math]::Max(0, $rightSplit.ClientSize.Height - $rightSplit.SplitterWidth)
  $photoMinimum = [math]::Max(25, [math]::Min(160, [int]($rightAvailable * 0.4)))
  $reviewMinimum = [math]::Max(25, [math]::Min(150, $rightAvailable - $photoMinimum))
  $rightMaximum = $rightAvailable - $reviewMinimum
  if ($rightMaximum -lt $photoMinimum) { return }
  $photoPreferred = [int]($rightAvailable * 0.7)
  $rightSplit.SplitterDistance = [math]::Max($photoMinimum, [math]::Min($photoPreferred, $rightMaximum))
  $rightSplit.Panel1MinSize = $photoMinimum
  $rightSplit.Panel2MinSize = $reviewMinimum
  Layout-LeftPanel
  Layout-RightPanel
}

$form.Add_Shown({
  [BlogListViewSpacing]::SetIconSpacing($photoList.Handle, 182, 168)
  [BlogListViewSpacing]::SetIconSpacing($availableList.Handle, 182, 168)
  $script:startupLayoutTimer = [Windows.Forms.Timer]::new()
  $script:startupLayoutTimer.Interval = 80
  $script:startupLayoutTimer.Add_Tick({
    $script:startupLayoutTimer.Stop()
    try {
      $mainSplit.PerformLayout()
      $rightSplit.PerformLayout()
      Initialize-SplitContainers
      Layout-LeftPanel
      Layout-RightPanel
    } catch { $status.Text = "분할 화면 초기화 실패: $($_.Exception.Message)" }
    finally {
      $script:startupLayoutTimer.Dispose()
      $script:startupLayoutTimer = $null
    }
  })
  $script:startupLayoutTimer.Start()
})

function Show-Error([string]$message) {
  if ($message -like '이동할 사진을 찾을 수 없습니다:*') {
    $choice = [Windows.Forms.MessageBox]::Show($form, "$message`n`n원본 사진 폴더를 다시 검색할까요? 누락된 사진은 해당 그룹에서 제외됩니다.", '사진 파일 누락', [Windows.Forms.MessageBoxButtons]::YesNo, [Windows.Forms.MessageBoxIcon]::Warning)
    if ($choice -eq [Windows.Forms.DialogResult]::Yes) {
      try { Invoke-PhotoRescan } catch { $status.Text = $_.Exception.Message; [void][Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '사진 재검색 실패', 'OK', 'Error') }
      return
    }
  }
  [void][Windows.Forms.MessageBox]::Show($form, $message, 'BlogStitch', 'OK', 'Warning')
  $status.Text = $message
}

function Current-Group {
  $i = $groupList.SelectedIndex
  if ($i -lt 0 -or $i -ge $script:layout.groups.Count) { return $null }
  return $script:layout.groups[$i]
}

function Find-GroupIndex([string]$id) {
  for ($i = 0; $i -lt $script:layout.groups.Count; $i++) {
    if ($script:layout.groups[$i].id -eq $id) { return $i }
  }
  return -1
}

function Get-Thumb([string]$name) {
  if ($script:thumbs.ContainsKey($name)) { return $script:thumbs[$name] }
  $entry = $script:photoMap[$name]
  if (-not $entry -or -not $entry.thumbnail) { throw "썸네일이 없습니다: $name" }
  $path = Join-Path $script:data.Manifest.thumbnailFolder $entry.thumbnail
  $source = [Drawing.Image]::FromFile($path)
  try {
    $canvasWidth = $script:photoImageSize.Width
    $canvasHeight = $script:photoImageSize.Height
    $bitmap = [Drawing.Bitmap]::new($canvasWidth, $canvasHeight)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
      $graphics.Clear([Drawing.Color]::White)
      $graphics.InterpolationMode = 'HighQualityBicubic'
      $scale = [math]::Min($canvasWidth / $source.Width, $canvasHeight / $source.Height)
      $width = [int][math]::Round($source.Width * $scale)
      $height = [int][math]::Round($source.Height * $scale)
      $graphics.DrawImage($source, [int](($canvasWidth - $width) / 2), [int](($canvasHeight - $height) / 2), $width, $height)
    } finally { $graphics.Dispose() }
    $script:thumbs[$name] = $bitmap
    return $bitmap
  } finally { $source.Dispose() }
}

function Ensure-Image([string]$name) {
  if (-not $images.Images.ContainsKey($name)) { $images.Images.Add($name, (Get-Thumb $name)) }
}

function Initialize-ReviewData([hashtable]$group) {
  $legacyId = if ($script:legacyGroupIds.ContainsKey([string]$group.id)) { $script:legacyGroupIds[[string]$group.id] } else { [string]$group.id }
  $legacy = if ($script:legacyContentMap.ContainsKey($legacyId)) { $script:legacyContentMap[$legacyId] } else { $null }
  if (-not $group.ContainsKey('draft')) { $group.draft = if ($legacy) { [string]$legacy.draft } else { '' } }
  if (-not $group.ContainsKey('factIds')) { $group.factIds = if ($legacy) { @($legacy.factIds | ForEach-Object { [string]$_ }) } else { @() } }
}

function Get-FactsText([hashtable]$group) {
  Initialize-ReviewData $group
  $lines = [Collections.Generic.List[string]]::new()
  foreach ($id in $group.factIds) {
    if (-not $script:factMap.ContainsKey([string]$id)) { continue }
    $fact = $script:factMap[[string]$id]
    $lines.Add("[$($fact.status)] $($fact.label)")
    $lines.Add([string]$fact.value)
    if ($fact.condition) { $lines.Add("조건: $($fact.condition)") }
    if ($fact.checkedAt) { $lines.Add("확인: $($fact.checkedAt)") }
    if ($fact.sources -and $fact.sources.Count -gt 0) { $lines.Add("출처: $($fact.sources -join ', ')") }
    $lines.Add('')
  }
  if ($lines.Count -eq 0) { return '이 그룹에 연결된 확인 정보가 없습니다.' }
  return ($lines -join [Environment]::NewLine).TrimEnd()
}

function Render-FactsGrid([hashtable]$group) {
  $factsGrid.Rows.Clear()
  if (-not $group) { return }
  Initialize-ReviewData $group
  foreach ($id in $group.factIds) {
    if (-not $script:factMap.ContainsKey([string]$id)) { continue }
    $fact = $script:factMap[[string]$id]
    $rowIndex = $factsGrid.Rows.Add([string]$fact.label, [string]$fact.value, [string]$fact.condition, ($fact.sources -join [Environment]::NewLine))
    $factsGrid.Rows[$rowIndex].Tag = [string]$id
  }
}

function Save-ReviewDraft {
  if (-not $script:reviewDirty -or -not $script:reviewGroupId) { return }
  $index = Find-GroupIndex $script:reviewGroupId
  if ($index -ge 0) {
    Initialize-ReviewData $script:layout.groups[$index]
    $script:layout.groups[$index].draft = $draftBox.Text
  }
  $script:reviewDirty = $false
}

function Update-FactFromGridRow($row) {
  if (-not $row -or -not $row.Tag) { return }
  $id = [string]$row.Tag
  if (-not $script:factMap.ContainsKey($id)) { return }
  $fact = $script:factMap[$id]
  $fact.label = [string]$row.Cells['label'].Value
  $fact.value = [string]$row.Cells['value'].Value
  $fact.condition = [string]$row.Cells['condition'].Value
  $sourceText = [string]$row.Cells['sources'].Value
  $fact.sources = @($sourceText -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Save-FactsGrid {
  $factsGrid.EndEdit()
  foreach ($row in $factsGrid.Rows) { Update-FactFromGridRow $row }
}

function Render-Review {
  Save-ReviewDraft
  $group = Current-Group
  $script:loadingReview = $true
  try {
    if (-not $group) {
      $script:reviewGroupId = $null
      $draftBox.Text = ''
      $factsBox.Text = ''
      $factsGrid.Rows.Clear()
      return
    }
    Initialize-ReviewData $group
    $script:reviewGroupId = [string]$group.id
    $draftBox.Text = [string]$group.draft
    $factsBox.Text = Get-FactsText $group
    Render-FactsGrid $group
  } finally { $script:loadingReview = $false }
}

function Render-Photos {
  $photoList.BeginUpdate()
  try {
    $photoList.Items.Clear()
    $group = Current-Group
    if (-not $group) { $rightTitle.Text = '그룹 안의 사진'; return }
    $rightTitle.Text = "$($group.title) - 선택된 사진 $($group.photos.Count)장"
    for ($i = 0; $i -lt $group.photos.Count; $i++) {
      $name = [string]$group.photos[$i]
      Ensure-Image $name
      $item = [Windows.Forms.ListViewItem]::new(('{0:D2}  {1}' -f ($i + 1), $name.Substring(9, 6)))
      $item.ImageKey = $name
      $item.Tag = $name
      $item.ToolTipText = $name
      [void]$photoList.Items.Add($item)
    }
  } finally { $photoList.EndUpdate() }
}

function Get-UsedPhotoNames {
  $used = @{}
  foreach ($group in $script:layout.groups) {
    foreach ($name in $group.photos) { $used[[string]$name] = $true }
  }
  return $used
}

function Render-AvailablePhotos {
  $availableList.BeginUpdate()
  try {
    $availableList.Items.Clear()
    $used = Get-UsedPhotoNames
    foreach ($name in ($script:photoMap.Keys | Sort-Object)) {
      if ($used.ContainsKey([string]$name)) { continue }
      Ensure-Image $name
      $item = [Windows.Forms.ListViewItem]::new($name.Substring(0, [math]::Min(18, $name.Length)))
      $item.ImageKey = $name
      $item.Tag = $name
      $item.ToolTipText = $name
      [void]$availableList.Items.Add($item)
    }
    $availableTitle.Text = "미선택 사진 $($availableList.Items.Count)장"
  } finally { $availableList.EndUpdate() }
  $deleteAvailablePhoto.Enabled = $availableList.SelectedItems.Count -gt 0
}

function Select-PhotoItems([Windows.Forms.ListView]$list, [string[]]$names) {
  $wanted = @{}
  foreach ($name in $names) { $wanted[[string]$name] = $true }
  foreach ($item in $list.Items) { $item.Selected = $wanted.ContainsKey([string]$item.Tag) }
  foreach ($item in $list.Items) {
    if ($item.Selected) { $item.EnsureVisible(); break }
  }
}

function Render-Groups([int]$selectedIndex) {
  $script:rendering = $true
  $groupList.BeginUpdate()
  try {
    $groupList.Items.Clear()
    foreach ($group in $script:layout.groups) { [void]$groupList.Items.Add($group) }
    if ($groupList.Items.Count -gt 0) {
      $groupList.SelectedIndex = [math]::Max(0, [math]::Min($selectedIndex, $groupList.Items.Count - 1))
    }
  } finally {
    $groupList.EndUpdate()
    $script:rendering = $false
  }
  Render-Photos
  Render-Review
  Render-AvailablePhotos
  $groupList.Invalidate()
}

function Save-State([string]$message) {
  Save-ReviewDraft
  Save-FactsGrid
  Sync-SelectedPhotoFolders
  $projectData = [ordered]@{
    schemaVersion = 2
    title = [string]$script:project.title
    manifestPath = [string]$script:project.manifestPath
    selectedPhotoFolder = if ($script:project.selectedPhotoFolder) { [string]$script:project.selectedPhotoFolder } else { 'SelectedPic' }
    layout = $script:layout
    facts = $script:factsData
  }
  $temporaryPath = "$($script:projectPath).$([guid]::NewGuid().ToString('N')).tmp"
  $backupPath = "$($script:projectPath).$([guid]::NewGuid().ToString('N')).bak"
  try {
    $json = ConvertTo-Json -InputObject $projectData -Depth 20
    [IO.File]::WriteAllText($temporaryPath, $json, [Text.UTF8Encoding]::new($false))
    if ([IO.File]::Exists($script:projectPath)) { [IO.File]::Replace($temporaryPath, $script:projectPath, $backupPath) }
    else { [IO.File]::Move($temporaryPath, $script:projectPath) }
  } finally {
    if ([IO.File]::Exists($temporaryPath)) { [IO.File]::Delete($temporaryPath) }
    if ([IO.File]::Exists($backupPath)) { [IO.File]::Delete($backupPath) }
  }
  $script:project = $projectData
  $script:factsDirty = $false
  $status.Text = "$message  ·  저장됨"
}

function Invoke-PhotoRescan([string]$PhotoFolder = '') {
  $dialog = $null
  try {
    if ($PhotoFolder) {
      $root = (Resolve-Path -LiteralPath $PhotoFolder).Path.TrimEnd('\')
    } else {
      $dialog = [Windows.Forms.FolderBrowserDialog]::new()
      $dialog.Description = '원본 사진이 있는 폴더를 선택하세요.'
      if (Test-Path -LiteralPath $script:layout.sourceFolder -PathType Container) { $dialog.SelectedPath = $script:layout.sourceFolder }
      if ($dialog.ShowDialog($form) -ne 'OK') { return }
      $root = (Resolve-Path -LiteralPath $dialog.SelectedPath).Path.TrimEnd('\')
    }
    $thumbnailScript = Join-Path $PSScriptRoot 'New-Thumbnails.ps1'
    $generatedManifest = Join-Path (Join-Path $root '_blog_thumbnails') 'manifest.json'
    $status.Text = '사진과 썸네일을 다시 검색하는 중입니다...'
    $form.UseWaitCursor = $true
    [Windows.Forms.Application]::DoEvents()
    & $thumbnailScript -PhotoFolder $root
    if (-not (Test-Path -LiteralPath $generatedManifest)) { throw '재검색 후 사진 목록을 찾지 못했습니다.' }
    $newManifest = Get-Content -LiteralPath $generatedManifest -Raw -Encoding UTF8 | ConvertFrom-Json
    $known = @{}
    foreach ($entry in $newManifest.files) { if ($entry.kind -eq 'photo') { $known[[string]$entry.relativePath] = $true } }
    $missing = [Collections.Generic.List[string]]::new()
    foreach ($group in $script:layout.groups) {
      $kept = [Collections.Generic.List[string]]::new()
      foreach ($name in $group.photos) {
        if ($known.ContainsKey([string]$name)) { $kept.Add([string]$name) } else { $missing.Add("$($group.title): $name") }
      }
      $group.photos = @($kept.ToArray())
    }
    $script:layout.sourceFolder = $root
    if ([IO.Path]::GetFullPath($generatedManifest) -ne [IO.Path]::GetFullPath($script:manifestPath)) {
      $script:project.manifestPath = $generatedManifest
      $script:manifestPath = $generatedManifest
    }
    Save-State '사진 재검색을 완료했습니다'
    foreach ($bitmap in $script:thumbs.Values) { $bitmap.Dispose() }
    $script:thumbs.Clear()
    $images.Images.Clear()
    $script:data = Read-BlogUploadLayout -LayoutData $script:layout -ManifestPath $script:manifestPath
    $script:layout = $script:data.Layout
    $script:photoMap = $script:data.PhotoMap
    Render-Groups 0
    $status.Text = if ($missing.Count -eq 0) { '사진 재검색을 완료했습니다.' } else { "사진 재검색을 완료했습니다. 찾지 못한 $($missing.Count)장을 그룹에서 제외했습니다: $($missing -join '; ')" }
  } finally {
    $form.UseWaitCursor = $false
    if ($dialog) { $dialog.Dispose() }
  }
}

function Open-BlogProject {
  $dialog = [Windows.Forms.OpenFileDialog]::new()
  try {
    $dialog.Filter = 'BlogStitch 프로젝트 (*.blog)|*.blog|이전 프로젝트 JSON (project.json)|project.json'
    $dialog.Title = '열 프로젝트 파일을 선택하세요'
    if ($script:projectPath) { $dialog.InitialDirectory = Split-Path -Parent $script:projectPath }
    if ($dialog.ShowDialog($form) -ne 'OK') { return }

    if ($script:reviewDirty -or $script:factsDirty) { Save-State '현재 프로젝트를 저장했습니다' }
    foreach ($bitmap in $script:thumbs.Values) { $bitmap.Dispose() }
    $script:thumbs.Clear()
    $images.Images.Clear()
    Load-BlogProjectData $dialog.FileName
    $form.Text = "BlogStitch · $($script:project.title)"
    $script:reviewDirty = $false
    $script:factsDirty = $false
    Render-Groups 0
    $status.Text = "프로젝트를 열었습니다: $($script:project.title)"
  } finally {
    $dialog.Dispose()
  }
}

function Prepare-Group([hashtable]$group) {
  return Export-BlogUploadGroup -Layout $script:layout -Group $group -SelectedPhotoRoot $script:selectedPhotoRoot
}

function Get-SelectedOriginalPaths([hashtable]$group, [string[]]$names) {
  $paths = [Collections.Generic.List[string]]::new()
  $selectedFolder = Join-Path $script:selectedPhotoRoot $group.id
  foreach ($name in $names) {
    $selectedPath = Join-Path $selectedFolder $name
    $sourcePath = if ([IO.File]::Exists($selectedPath)) { $selectedPath } else { Join-Path $script:layout.sourceFolder $name }
    if (-not [IO.File]::Exists($sourcePath)) { throw "원본 사진을 찾을 수 없습니다: $name" }
    $paths.Add([IO.Path]::GetFullPath($sourcePath))
  }
  return [string[]]$paths.ToArray()
}

function Get-UnselectedPhotoPath([string]$name) {
  if ($name -match '(^|[\\/])\.\.([\\/]|$)') { throw "사진 경로가 올바르지 않습니다: $name" }
  $root = [IO.Path]::GetFullPath($script:layout.sourceFolder).TrimEnd('\')
  $path = [IO.Path]::GetFullPath((Join-Path $root $name))
  if (-not $path.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) { throw "사진 경로가 원본 폴더 밖에 있습니다: $name" }
  return $path
}

function Copy-PhotosToUnselectedFolder {
  $dialog = [Windows.Forms.OpenFileDialog]::new()
  $dialog.Title = '미선택 사진 폴더에 복사할 사진 선택'
  $dialog.Filter = '사진 파일|*.jpg;*.jpeg;*.png;*.bmp;*.webp;*.heic'
  $dialog.Multiselect = $true
  try {
    if ($dialog.ShowDialog($form) -ne 'OK') { return }
    $root = [IO.Path]::GetFullPath($script:layout.sourceFolder).TrimEnd('\')
    $copied = 0
    $identical = 0
    $conflicts = [Collections.Generic.List[string]]::new()
    foreach ($source in $dialog.FileNames) {
      $target = Join-Path $root ([IO.Path]::GetFileName($source))
      if ([IO.Path]::GetFullPath($source) -eq [IO.Path]::GetFullPath($target)) { $identical++; continue }
      if ([IO.File]::Exists($target)) {
        $same = ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -eq (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash)
        if ($same) { $identical++ } else { $conflicts.Add([IO.Path]::GetFileName($source)) }
        continue
      }
      [IO.File]::Copy($source, $target)
      $copied++
    }
    if ($copied -gt 0) { Invoke-PhotoRescan -PhotoFolder $root }
    if ($conflicts.Count -gt 0) {
      [void][Windows.Forms.MessageBox]::Show($form, "같은 이름의 다른 사진은 덮어쓰지 않았습니다:`n$($conflicts -join ', ')", '사진 추가', 'OK', 'Warning')
    }
    if ($copied -eq 0 -and $conflicts.Count -eq 0) { $status.Text = "새로 복사한 사진이 없습니다. 동일한 사진 $identical`장은 그대로 유지했습니다." }
  } finally { $dialog.Dispose() }
}

function Delete-UnselectedPhotos {
  $names = @($availableList.SelectedItems | Sort-Object Index | ForEach-Object { [string]$_.Tag })
  if ($names.Count -eq 0) { return }
  $choice = [Windows.Forms.MessageBox]::Show($form, "선택한 $($names.Count)장의 미선택 사진을 휴지통으로 보낼까요?", '미선택 사진 삭제', 'YesNo', 'Warning')
  if ($choice -ne 'Yes') { return }
  foreach ($name in $names) {
    $path = Get-UnselectedPhotoPath $name
    if ([IO.File]::Exists($path)) {
      [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
        $path,
        [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
        [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin
      )
    }
  }
  Invoke-PhotoRescan -PhotoFolder $script:layout.sourceFolder
}

function Add-AvailablePhotosToCurrentGroup([string[]]$names) {
  $group = Current-Group
  if (-not $group) { return }
  $items = [Collections.ArrayList]::new()
  $items.AddRange([object[]]$group.photos)
  $added = 0
  foreach ($name in $names) {
    if ($items.Contains($name)) { continue }
    [void]$items.Add($name)
    $added++
  }
  if ($added -eq 0) { return }
  $group.photos = @($items.ToArray())
  Save-State "$added`장의 미선택 사진을 그룹에 추가했습니다"
  Render-Groups $groupList.SelectedIndex
  Select-PhotoItems $photoList $names
}

function Sync-SelectedPhotoFolders {
  $root = [IO.Path]::GetFullPath($script:layout.sourceFolder).TrimEnd('\')
  $selectedRoot = $script:selectedPhotoRoot
  [IO.Directory]::CreateDirectory($selectedRoot) | Out-Null
  $expected = @{}

  foreach ($group in $script:layout.groups) {
    if ([string]$group.id -notmatch '^[a-zA-Z0-9_-]+$') { throw "그룹 폴더명이 올바르지 않습니다: $($group.id)" }
    $groupFolder = Join-Path $selectedRoot ([string]$group.id)
    [IO.Directory]::CreateDirectory($groupFolder) | Out-Null
    foreach ($name in $group.photos) {
      if ([string]$name -notmatch '^[^\\/]+\.(jpg|jpeg|png|bmp|webp)$') { throw "사진 파일명이 올바르지 않습니다: $name" }
      $target = Join-Path $groupFolder $name
      $expected[[string]$name] = $target
      if ([IO.File]::Exists($target)) { continue }
      $source = Join-Path $root $name
      if (-not [IO.File]::Exists($source)) {
        $previous = Get-ChildItem -LiteralPath $selectedRoot -File -Recurse -Filter $name -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($previous) { $source = $previous.FullName } else { throw "이동할 사진을 찾을 수 없습니다: $name" }
      }
      [IO.File]::Move($source, $target)
    }
  }

  foreach ($file in (Get-ChildItem -LiteralPath $selectedRoot -File -Recurse -ErrorAction SilentlyContinue)) {
    $name = $file.Name
    if ($expected.ContainsKey($name) -and $file.FullName -eq $expected[$name]) { continue }
    if (-not $script:photoMap.ContainsKey($name)) { continue }
    $restore = Join-Path $root $name
    if (-not [IO.File]::Exists($restore)) { [IO.File]::Move($file.FullName, $restore) }
  }
}

$groupList.Add_DrawItem({
  param($sender, $e)
  if ($e.Index -lt 0) { return }
  $group = $script:layout.groups[$e.Index]
  $selected = ($e.State -band [Windows.Forms.DrawItemState]::Selected) -ne 0
  $bg = if ($selected) { [Drawing.Color]::FromArgb(221, 237, 255) } else { [Drawing.Color]::White }
  $brush = [Drawing.SolidBrush]::new($bg)
  try { $e.Graphics.FillRectangle($brush, $e.Bounds) } finally { $brush.Dispose() }
  $e.Graphics.DrawRectangle([Drawing.Pens]::Gainsboro, $e.Bounds.X + 2, $e.Bounds.Y + 2, $e.Bounds.Width - 5, $e.Bounds.Height - 5)
  if ($group.photos.Count -gt 0) {
    try { $e.Graphics.DrawImage((Get-Thumb $group.photos[0]), $e.Bounds.X + 8, $e.Bounds.Y + 10, 96, 72) } catch { }
  }
  $titleFont = [Drawing.Font]::new('Malgun Gothic', 10, [Drawing.FontStyle]::Bold)
  $subFont = [Drawing.Font]::new('Malgun Gothic', 9)
  try {
    $e.Graphics.DrawString(('{0:D2}. {1}' -f ($e.Index + 1), $group.title), $titleFont, [Drawing.Brushes]::Black, $e.Bounds.X + 112, $e.Bounds.Y + 15)
    $e.Graphics.DrawString("$($group.photos.Count)장 · 끌어서 이동/업로드", $subFont, [Drawing.Brushes]::DimGray, $e.Bounds.X + 112, $e.Bounds.Y + 50)
  } finally { $titleFont.Dispose(); $subFont.Dispose() }
})

$groupList.Add_SelectedIndexChanged({
  if (-not $script:rendering) {
    Render-Photos
    Render-Review
  }
})
$draftBox.Add_TextChanged({ if (-not $script:loadingReview) { $script:reviewDirty = $true } })
$factsGrid.Add_CellValueChanged({
  param($sender, $e)
  if ($script:loadingReview -or $e.RowIndex -lt 0) { return }
  Update-FactFromGridRow $factsGrid.Rows[$e.RowIndex]
  $script:factsDirty = $true
})
$factsGrid.Add_CellContentClick({
  param($sender, $e)
  if ($e.RowIndex -lt 0 -or $e.ColumnIndex -ne $factsGrid.Columns['sources'].Index) { return }
  $text = [string]$factsGrid.Rows[$e.RowIndex].Cells['sources'].Value
  $match = [regex]::Match($text, 'https?://[^\s]+', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
  if (-not $match.Success) { return }
  try { Start-Process -FilePath $match.Value }
  catch { Show-Error "출처 링크를 열 수 없습니다: $($match.Value)" }
})
$groupList.Add_MouseDown({ param($sender, $e)
  $script:mouseStart = $e.Location
  $script:groupDragIndex = $groupList.IndexFromPoint($e.Location)
})
$groupList.Add_MouseMove({ param($sender, $e)
  if ($e.Button -ne 'Left' -or $script:groupDragIndex -lt 0) { return }
  if ([math]::Abs($e.X - $script:mouseStart.X) -lt 6 -and [math]::Abs($e.Y - $script:mouseStart.Y) -lt 6) { return }
  $index = $script:groupDragIndex
  $script:groupDragIndex = -1
  $group = $script:layout.groups[$index]
  try {
    $export = Prepare-Group $group
    $dataObject = [Windows.Forms.DataObject]::new()
    $dataObject.SetData('BlogGroupId', [string]$group.id)
    $dataObject.SetData([Windows.Forms.DataFormats]::FileDrop, [string[]]$export.Paths)
    $status.Text = "$($group.title) · $($export.Paths.Count)장 준비됨. 네이버 글쓰기 창의 원하는 위치에 놓으세요."
    [void]$groupList.DoDragDrop($dataObject, ([Windows.Forms.DragDropEffects]::Copy -bor [Windows.Forms.DragDropEffects]::Move))
  } catch { Show-Error $_.Exception.Message }
})

$photoList.Add_ItemDrag({ param($sender, $e)
  $group = Current-Group
  if (-not $group -or -not $e.Item) { return }
  $names = @($photoList.SelectedItems | Sort-Object Index | ForEach-Object { [string]$_.Tag })
  if ($names.Count -eq 0) { return }
  $dataObject = [Windows.Forms.DataObject]::new()
  $dataObject.SetData('BlogPhotoNames', [string[]]$names)
  $dataObject.SetData('BlogSourceGroupId', [string]$group.id)
  $dataObject.SetData([Windows.Forms.DataFormats]::FileDrop, (Get-SelectedOriginalPaths $group $names))
  [void]$photoList.DoDragDrop($dataObject, ([Windows.Forms.DragDropEffects]::Copy -bor [Windows.Forms.DragDropEffects]::Move))
})
$photoList.Add_MouseDoubleClick({ param($sender, $e)
  $item = $photoList.GetItemAt($e.X, $e.Y)
  $group = Current-Group
  if (-not $item -or -not $group) { return }
  try {
    $path = @(Get-SelectedOriginalPaths $group @([string]$item.Tag))[0]
    Start-Process -FilePath $path
  } catch { Show-Error $_.Exception.Message }
})

$availableList.Add_ItemDrag({ param($sender, $e)
  if (-not $e.Item) { return }
  $names = @($availableList.SelectedItems | Sort-Object Index | ForEach-Object { [string]$_.Tag })
  if ($names.Count -eq 0) { return }
  $dataObject = [Windows.Forms.DataObject]::new()
  $dataObject.SetData('BlogAvailablePhotoNames', [string[]]$names)
  [void]$availableList.DoDragDrop($dataObject, [Windows.Forms.DragDropEffects]::Copy)
})
$availableList.Add_MouseDoubleClick({ param($sender, $e)
  $item = $availableList.GetItemAt($e.X, $e.Y)
  if (-not $item) { return }
  try {
    $path = Get-UnselectedPhotoPath ([string]$item.Tag)
    if (-not [IO.File]::Exists($path)) { throw "원본 사진을 찾을 수 없습니다: $($item.Tag)" }
    Start-Process -FilePath $path
  } catch { Show-Error $_.Exception.Message }
})
$availableList.Add_SelectedIndexChanged({ $deleteAvailablePhoto.Enabled = $availableList.SelectedItems.Count -gt 0 })
$availableOpenFolder.Add_Click({
  try { Start-Process -FilePath 'explorer.exe' -ArgumentList @($script:layout.sourceFolder) }
  catch { Show-Error $_.Exception.Message }
})
$addAvailablePhoto.Add_Click({ try { Copy-PhotosToUnselectedFolder } catch { Show-Error $_.Exception.Message } })
$deleteAvailablePhoto.Add_Click({ try { Delete-UnselectedPhotos } catch { Show-Error $_.Exception.Message } })

$groupList.Add_DragEnter({ param($sender, $e)
  if ($e.Data.GetDataPresent('BlogGroupId') -or $e.Data.GetDataPresent('BlogPhotoNames')) { $e.Effect = 'Move' }
  elseif ($e.Data.GetDataPresent('BlogAvailablePhotoNames')) { $e.Effect = 'Copy' }
})
$groupList.Add_DragOver({ param($sender, $e)
  $point = $groupList.PointToClient([Drawing.Point]::new($e.X, $e.Y))
  $target = $groupList.IndexFromPoint($point)
  if ($target -lt 0) { $e.Effect = 'None' }
  elseif ($e.Data.GetDataPresent('BlogAvailablePhotoNames')) { $e.Effect = 'Copy' }
  elseif ($e.Data.GetDataPresent('BlogGroupId') -or $e.Data.GetDataPresent('BlogPhotoNames')) { $e.Effect = 'Move' }
  else { $e.Effect = 'None' }
})
$groupList.Add_DragDrop({ param($sender, $e)
  try {
    $point = $groupList.PointToClient([Drawing.Point]::new($e.X, $e.Y))
    $target = $groupList.IndexFromPoint($point)
    if ($target -lt 0) { return }
    if ($e.Data.GetDataPresent('BlogAvailablePhotoNames')) {
      $names = @([string[]]$e.Data.GetData('BlogAvailablePhotoNames'))
      $items = [Collections.ArrayList]::new()
      $items.AddRange([object[]]$script:layout.groups[$target].photos)
      $added = 0
      foreach ($name in $names) { if (-not $items.Contains($name)) { [void]$items.Add($name); $added++ } }
      $script:layout.groups[$target].photos = @($items.ToArray())
      Save-State "$added`장의 미선택 사진을 그룹에 추가했습니다"
      Render-Groups $target
      Select-PhotoItems $photoList $names
    } elseif ($e.Data.GetDataPresent('BlogGroupId')) {
      $id = [string]$e.Data.GetData('BlogGroupId')
      $source = Find-GroupIndex $id
      if ($source -lt 0 -or $source -eq $target) { return }
      $items = [Collections.ArrayList]::new()
      $items.AddRange([object[]]$script:layout.groups)
      $group = $items[$source]
      $items.RemoveAt($source)
      $items.Insert($target, $group)
      $script:layout.groups = @($items.ToArray())
      Save-State '그룹 순서를 바꿨습니다'
      Render-Groups $target
    } elseif ($e.Data.GetDataPresent('BlogPhotoNames')) {
      $names = @([string[]]$e.Data.GetData('BlogPhotoNames'))
      $source = Find-GroupIndex ([string]$e.Data.GetData('BlogSourceGroupId'))
      if ($source -lt 0 -or $source -eq $target) { return }
      $from = [Collections.ArrayList]::new()
      $from.AddRange([object[]]$script:layout.groups[$source].photos)
      foreach ($name in $names) { [void]$from.Remove($name) }
      $to = [Collections.ArrayList]::new()
      $to.AddRange([object[]]$script:layout.groups[$target].photos)
      foreach ($name in $names) { if (-not $to.Contains($name)) { [void]$to.Add($name) } }
      $script:layout.groups[$source].photos = @($from.ToArray())
      $script:layout.groups[$target].photos = @($to.ToArray())
      Save-State "$($names.Count)장의 사진을 다른 그룹으로 옮겼습니다"
      Render-Groups $target
      Select-PhotoItems $photoList $names
    }
  } catch { Show-Error $_.Exception.Message }
})

$photoList.Add_DragEnter({ param($sender, $e)
  if ($e.Data.GetDataPresent('BlogPhotoNames')) { $e.Effect = 'Move' }
  elseif ($e.Data.GetDataPresent('BlogAvailablePhotoNames')) { $e.Effect = 'Copy' }
})
$photoList.Add_DragOver({ param($sender, $e)
  if ($e.Data.GetDataPresent('BlogPhotoNames')) { $e.Effect = 'Move' }
  elseif ($e.Data.GetDataPresent('BlogAvailablePhotoNames')) { $e.Effect = 'Copy' }
  else { $e.Effect = 'None' }
})
$photoList.Add_DragDrop({ param($sender, $e)
  try {
    $group = Current-Group
    if (-not $group) { return }
    if ($e.Data.GetDataPresent('BlogAvailablePhotoNames')) {
      Add-AvailablePhotosToCurrentGroup @([string[]]$e.Data.GetData('BlogAvailablePhotoNames'))
      return
    }
    $names = @([string[]]$e.Data.GetData('BlogPhotoNames'))
    $source = Find-GroupIndex ([string]$e.Data.GetData('BlogSourceGroupId'))
    if ($source -lt 0 -or $script:layout.groups[$source].id -ne $group.id) { return }
    $point = $photoList.PointToClient([Drawing.Point]::new($e.X, $e.Y))
    $targetItem = $photoList.GetItemAt($point.X, $point.Y)
    if ($targetItem -and $names -contains [string]$targetItem.Tag) { return }
    $items = [Collections.ArrayList]::new()
    $items.AddRange([object[]]$group.photos)
    foreach ($name in $names) { [void]$items.Remove($name) }
    $target = if ($targetItem) { $items.IndexOf([string]$targetItem.Tag) } else { $items.Count }
    if ($target -lt 0) { $target = $items.Count }
    foreach ($name in $names) { $items.Insert($target, $name); $target++ }
    $group.photos = @($items.ToArray())
    Save-State "$($names.Count)장의 사진 순서를 바꿨습니다"
    Render-Groups $groupList.SelectedIndex
    Select-PhotoItems $photoList $names
  } catch { Show-Error $_.Exception.Message }
})

$availableList.Add_DragEnter({ param($sender, $e)
  if ($e.Data.GetDataPresent('BlogPhotoNames')) { $e.Effect = 'Move' }
})
$availableList.Add_DragOver({ param($sender, $e)
  $e.Effect = if ($e.Data.GetDataPresent('BlogPhotoNames')) { 'Move' } else { 'None' }
})
$availableList.Add_DragDrop({ param($sender, $e)
  try {
    $names = @([string[]]$e.Data.GetData('BlogPhotoNames'))
    $source = Find-GroupIndex ([string]$e.Data.GetData('BlogSourceGroupId'))
    if ($source -lt 0) { return }
    $items = [Collections.ArrayList]::new()
    $items.AddRange([object[]]$script:layout.groups[$source].photos)
    foreach ($name in $names) { [void]$items.Remove($name) }
    $script:layout.groups[$source].photos = @($items.ToArray())
    Save-State "$($names.Count)장의 사진을 미선택 사진으로 옮겼습니다"
    Render-Groups $source
    Select-PhotoItems $availableList $names
  } catch { Show-Error $_.Exception.Message }
})

$addGroup.Add_Click({
  $title = [Microsoft.VisualBasic.Interaction]::InputBox('새 그룹 이름', '그룹 추가', '새 사진 그룹')
  if ([string]::IsNullOrWhiteSpace($title)) { return }
  $group = @{ id=('group_' + [guid]::NewGuid().ToString('N').Substring(0, 8)); title=$title.Trim(); photos=@(); draft=''; factIds=@() }
  $script:layout.groups = @($script:layout.groups) + @($group)
  Save-State '그룹을 추가했습니다'
  Render-Groups ($script:layout.groups.Count - 1)
})

function Rename-CurrentGroup {
  $group = Current-Group
  if (-not $group) { return }
  $title = [Microsoft.VisualBasic.Interaction]::InputBox('그룹 이름', '이름 변경', $group.title)
  if ([string]::IsNullOrWhiteSpace($title)) { return }
  $group.title = $title.Trim()
  Save-State '그룹 이름을 바꿨습니다'
  Render-Groups $groupList.SelectedIndex
}

$groupList.Add_MouseDoubleClick({ Rename-CurrentGroup })

$deleteGroup.Add_Click({
  $group = Current-Group
  if (-not $group) { return }
  $choice = [Windows.Forms.MessageBox]::Show($form, "'$($group.title)' 그룹을 삭제할까요?`n그룹 안의 사진은 미선택 사진으로 돌아갑니다.", '그룹 삭제', 'YesNo', 'Warning')
  if ($choice -ne 'Yes') { return }
  $index = $groupList.SelectedIndex
  $items = [Collections.ArrayList]::new()
  $items.AddRange([object[]]$script:layout.groups)
  $items.RemoveAt($index)
  $script:layout.groups = @($items.ToArray())
  Save-State '그룹을 삭제했습니다. 사진은 미선택 사진으로 돌아갔습니다'
  Render-Groups ($index - 1)
})

$openFolder.Add_Click({
  $group = Current-Group
  if (-not $group) { return }
  try {
    Sync-SelectedPhotoFolders
    $folder = Join-Path $script:selectedPhotoRoot ([string]$group.id)
    Start-Process -FilePath 'explorer.exe' -ArgumentList @($folder)
    $status.Text = '그룹 폴더를 열었습니다. 사진을 모두 선택해 네이버 편집창으로 끌어 놓을 수 있습니다.'
  } catch { Show-Error $_.Exception.Message }
})

$rescanButton.Add_Click({ try { Invoke-PhotoRescan } catch { Show-Error $_.Exception.Message } })
$openProjectButton.Add_Click({ try { Open-BlogProject } catch { Show-Error $_.Exception.Message } })
$saveButton.Add_Click({ try { Save-ReviewDraft; Save-State '배치와 본문을 저장했습니다' } catch { Show-Error $_.Exception.Message } })
$form.Add_FormClosing({
  if ($script:reviewDirty -or $script:factsDirty) {
    try { Save-State '본문과 확인 정보를 저장했습니다' } catch { Show-Error $_.Exception.Message }
  }
})
$form.Add_FormClosed({
  foreach ($bitmap in $script:thumbs.Values) { $bitmap.Dispose() }
  $images.Dispose()
})

Render-Groups 0
if ($SmokeTestPath) {
  Render-Groups 1
  if ($SmokeTestSmall) {
    $form.WindowState = 'Normal'
    $form.ClientSize = [Drawing.Size]::new(930, 600)
  }
  $form.Show()
  [Windows.Forms.Application]::DoEvents()
  if ($script:startupLayoutTimer) {
    $script:startupLayoutTimer.Stop()
    $script:startupLayoutTimer.Dispose()
    $script:startupLayoutTimer = $null
  }
  $mainSplit.PerformLayout()
  $rightSplit.PerformLayout()
  Initialize-SplitContainers
  Layout-LeftPanel
  Layout-RightPanel
  $bitmap = [Drawing.Bitmap]::new($form.Width, $form.Height)
  try {
    $form.DrawToBitmap($bitmap, [Drawing.Rectangle]::new(0, 0, $bitmap.Width, $bitmap.Height))
    $bitmap.Save([IO.Path]::GetFullPath($SmokeTestPath), [Drawing.Imaging.ImageFormat]::Png)
  } finally { $bitmap.Dispose(); $form.Close(); $form.Dispose() }
  return
}
[void]$form.ShowDialog()
$form.Dispose()
