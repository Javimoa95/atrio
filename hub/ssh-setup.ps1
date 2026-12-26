# ATRIO · one-time setup of Windows' SSH server for Termius (run as administrator).
# Key-only logins, reachable only from Tailscale addresses (100.64.0.0/10), nothing open to the internet.
$ErrorActionPreference = 'Stop'
$log = Join-Path $PSScriptRoot 'data\ssh-setup.log'
function Say($m) { "$(Get-Date -Format s)  $m" | Tee-Object -FilePath $log -Append }
try {
  Say 'start'
  $cfg = 'C:\ProgramData\ssh\sshd_config'
  if (-not (Test-Path $cfg)) {   # first start creates the config and host keys
    Start-Service sshd; Start-Sleep 3; Stop-Service sshd
  }
  $text = Get-Content $cfg -Raw
  if ($text -notmatch '# ATRIO hardening') {
    $hard = @"
# ATRIO hardening (first value wins in sshd_config)
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PubkeyAuthentication yes
AllowUsers $env:USERNAME
MaxAuthTries 3
LoginGraceTime 30
AllowTcpForwarding no
AllowAgentForwarding no
GatewayPorts no
PermitTunnel no
X11Forwarding no

"@
    Set-Content -Path $cfg -Value ($hard + $text) -Encoding ascii
    Say 'sshd_config hardened'
  }
  # key files (admins use the ProgramData one); only SYSTEM and Administrators may read it
  $ak = 'C:\ProgramData\ssh\administrators_authorized_keys'
  if (-not (Test-Path $ak)) { New-Item -ItemType File -Path $ak | Out-Null }
  icacls $ak /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null
  $uk = Join-Path $env:USERPROFILE '.ssh\authorized_keys'
  if (-not (Test-Path $uk)) { New-Item -ItemType Directory -Force -Path (Split-Path $uk) | Out-Null; New-Item -ItemType File -Path $uk | Out-Null }
  Say 'key files ready'
  # firewall: only Tailscale addresses
  Set-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -RemoteAddress '100.64.0.0/10' -Profile Any -Enabled True
  Say 'firewall limited to 100.64.0.0/10'
  Set-Service sshd -StartupType Automatic
  Start-Service sshd
  Say ("sshd " + (Get-Service sshd).Status)
  $admin = (whoami /groups) -match 'S-1-5-32-544'
  Say ("user is admin: " + [bool]$admin)
  Say 'OK'
} catch { Say ("ERROR " + $_.Exception.Message) }
