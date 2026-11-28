# One command for the "with files" version of a Folio release:
#   1. downloads Folio.ipa from the GitHub release
#   2. copies your folder, turns Word and PowerPoint files into PDFs (needs Microsoft Office)
#      and shrinks big pictures inside the PDFs (needs Python with PyMuPDF)
#   3. puts the files inside the app (add-files-to-ipa.ps1, needs 7-Zip)
#   4. with -Upload, adds it to the same release as Folio-with-files.ipa
#
#   powershell -ExecutionPolicy Bypass -File scripts\make-with-files-ipa.ps1 -Folder C:\Path\To\Course -Out Folio-with-files.ipa [-Tag v1.14] [-Upload]
param(
    [Parameter(Mandatory = $true)] [string]$Folder,
    [Parameter(Mandatory = $true)] [string]$Out,
    [string]$Tag = '',
    [string]$Repo = 'Hamzasaif533/folio-notes',
    [switch]$Upload
)
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$base = (Resolve-Path $Folder).Path.TrimEnd('\', '/')
$name = Split-Path $base -Leaf
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("folio-files-" + [guid]::NewGuid())
$stage = Join-Path $work $name
New-Item -ItemType Directory -Force $stage | Out-Null

try {
    # 1. The app.
    if (-not $Tag) { $Tag = (gh release view -R $Repo --json tagName -q .tagName) }
    Write-Output "Release $Tag"
    gh release download $Tag -R $Repo -p 'Folio.ipa' -D $work --clobber
    $ipa = Join-Path $work 'Folio.ipa'

    # 2. The files.
    Copy-Item -Recurse -Force (Join-Path $base '*') $stage
    $office = Get-ChildItem -LiteralPath $stage -Recurse -File |
        Where-Object { $_.Extension -match '^\.(docx?|pptx?)$' -and $_.Name -notlike '~$*' }
    if ($office) {
        $word = $null; $ppt = $null
        foreach ($f in $office) {
            $pdf = [System.IO.Path]::ChangeExtension($f.FullName, '.pdf')
            try {
                if ($f.Extension -match '^\.docx?$') {
                    if (-not $word) { $word = New-Object -ComObject Word.Application; $word.Visible = $false }
                    $d = $word.Documents.Open($f.FullName, $false, $true)
                    $d.SaveAs([ref]$pdf, [ref]17)   # 17 = PDF
                    $d.Close([ref]0)
                } else {
                    if (-not $ppt) { $ppt = New-Object -ComObject PowerPoint.Application }
                    $p = $ppt.Presentations.Open($f.FullName, $true, $false, $false)
                    $p.SaveAs($pdf, 32)             # 32 = PDF
                    $p.Close()
                }
                if (Test-Path -LiteralPath $pdf) { Remove-Item -LiteralPath $f.FullName; Write-Output "PDF: $($f.Name)" }
            } catch {
                Write-Output "Kept $($f.Name) as it is ($($_.Exception.Message))"
            }
        }
        if ($word) { $word.Quit() }
        if ($ppt) { $ppt.Quit() }
    }
    python (Join-Path $here 'shrink-pdfs.py') $stage

    # 3. Inside the app.
    & (Join-Path $here 'add-files-to-ipa.ps1') -Ipa $ipa -Folder $stage -Out $Out

    # 4. On GitHub.
    if ($Upload) {
        gh release upload $Tag (Resolve-Path $Out).Path -R $Repo --clobber
        Write-Output "Uploaded to $Tag"
    }
} finally {
    Remove-Item -Recurse -Force -LiteralPath $work -ErrorAction SilentlyContinue
}
