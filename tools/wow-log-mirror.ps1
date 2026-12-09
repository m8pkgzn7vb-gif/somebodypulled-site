& {
  # Somebody Pulled - WoW log mirror for the Raid Logger.
  # Chrome won't let websites read folders inside Program Files, where WoW installs.
  # While this window is open, it copies new lines from WoW's combat and chat logs into
  # "SP Raid Logs" in your user folder, which the Raid Logger can read. It only reads WoW's
  # Logs folder and only writes to that one folder. Close the window (or press Ctrl+C) to stop.
  $ErrorActionPreference = 'Stop'
  $candidates = @(
    (Join-Path ${env:ProgramFiles(x86)} 'World of Warcraft\_forever_\Logs'),
    (Join-Path $env:ProgramFiles 'World of Warcraft\_forever_\Logs'),
    'C:\Games\World of Warcraft\_forever_\Logs'
  )
  $src = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
  if (-not $src) { $src = Read-Host 'Paste the full path of your WoW Forever Logs folder' }
  if (-not (Test-Path -LiteralPath $src)) { Write-Host "Can't find $src" -ForegroundColor Red; return }
  $dst = Join-Path $env:USERPROFILE 'SP Raid Logs'
  New-Item -ItemType Directory -Force -Path $dst | Out-Null
  # tidy up copies older than a week
  Get-ChildItem -LiteralPath $dst -File | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-7) } | Remove-Item -Force

  Write-Host ''
  Write-Host 'Somebody Pulled - WoW log mirror' -ForegroundColor Yellow
  Write-Host "Reading : $src"
  Write-Host "Copying : $dst"
  Write-Host 'In the Raid Logger, choose the "SP Raid Logs" folder in your user folder.'
  Write-Host 'Leave this window open while you raid. Ctrl+C or close it to stop.' -ForegroundColor Yellow
  Write-Host ''

  $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
  $buf = New-Object byte[] 1048576
  $lastNote = Get-Date
  while ($true) {
    $files = Get-ChildItem -LiteralPath $src -File |
      Where-Object { ($_.Name -like 'WoWCombatLog*.txt' -or $_.Name -like 'WoWChatLog*.txt') -and $_.LastWriteTime -gt (Get-Date).AddHours(-12) }
    foreach ($f in $files) {
      try {
        $target = Join-Path $dst $f.Name
        $in = [System.IO.File]::Open($f.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
        try {
          $done = 0
          if (Test-Path -LiteralPath $target) { $done = (Get-Item -LiteralPath $target).Length }
          if ($in.Length -lt $done) { Remove-Item -LiteralPath $target -Force; $done = 0 }   # WoW started the file over
          if ($in.Length -gt $done) {
            [void]$in.Seek($done, [System.IO.SeekOrigin]::Begin)
            $out = [System.IO.File]::Open($target, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
            try { while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) { $out.Write($buf, 0, $n) } } finally { $out.Close() }
          }
        } finally { $in.Close() }
      } catch { }
    }
    if (((Get-Date) - $lastNote).TotalSeconds -ge 60) {
      $lastNote = Get-Date
      Write-Host ("{0:HH:mm} still copying ({1} log file(s) active)" -f (Get-Date), @($files).Count)
    }
    Start-Sleep -Seconds 1
  }
}
