[CmdletBinding()]
param(
    [string]$BaseVhdx = "C:\HyperV\Base\ubuntu-24.04-base.vhdx",
    [string]$VmRoot = "C:\VMs",
    [string]$VmName = "openstack-2324802010216",
    [string]$VmIp = "192.168.40.50",
    [string]$VmGateway = "192.168.40.2",
    [string]$VmMac = "00:50:56:20:00:50",
    [int]$Vcpus = 6,
    [int]$MemoryMB = 10240,
    [int]$DiskGB = 60,
    [string]$SshPubKeyPath = "$env:USERPROFILE\.ssh\id_ed25519.pub",
    [string]$EnvFile = "",
    [switch]$ForceRecreate
)

$ErrorActionPreference = "Stop"

if (-not $EnvFile) {
    $EnvFile = Join-Path (Split-Path -Parent $PSScriptRoot) ".env"
}

if (-not (Test-Path -LiteralPath $SshPubKeyPath)) {
    throw "SSH public key not found: $SshPubKeyPath"
}

$qemu = Get-ChildItem "C:\Program Files", "C:\Program Files (x86)" -Filter "qemu-img.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
if (-not $qemu) {
    $qemu = (Get-Command qemu-img.exe -ErrorAction SilentlyContinue).Source
}
if (-not $qemu) {
    throw "qemu-img.exe not found"
}

$vmDir = Join-Path $VmRoot $VmName
$osVmdk = Join-Path $vmDir "$VmName.vmdk"
$seedVhdx = Join-Path $vmDir "cidata.vhdx"
$seedVmdk = Join-Path $vmDir "cidata.vmdk"
$vmxPath = Join-Path $vmDir "$VmName.vmx"

if ((Test-Path -LiteralPath $vmxPath) -and (-not $ForceRecreate)) {
    Write-Output "SKIP existing VMX: $vmxPath"
    return
}

if (-not (Test-Path -LiteralPath $BaseVhdx)) {
    throw "Base VHDX not found: $BaseVhdx"
}

if (Test-Path -LiteralPath $vmDir) {
    Remove-Item -LiteralPath $vmDir -Recurse -Force
}
New-Item -ItemType Directory -Path $vmDir -Force | Out-Null

# Expand base dynamic VHDX logical capacity to 60 GB before converting to thin VMDK
Set-ItemProperty -Path $BaseVhdx -Name IsReadOnly -Value $false
if ((Get-VHD -Path $BaseVhdx).Size -lt ($DiskGB * 1GB)) {
    Resize-VHD -Path $BaseVhdx -SizeBytes ($DiskGB * 1GB)
}
& $qemu convert -f vhdx -O vmdk -o adapter_type=lsilogic,subformat=monolithicSparse $BaseVhdx $osVmdk
if ($LASTEXITCODE -ne 0) { throw "qemu-img convert failed for OS VMDK" }

$sshPubKey = (Get-Content -LiteralPath $SshPubKeyPath -Raw).Trim()
$sudoPwHash = ""
if ($env:VM_SUDO_PW_HASH) {
    $sudoPwHash = $env:VM_SUDO_PW_HASH.Trim()
} elseif (Test-Path -LiteralPath $EnvFile) {
    foreach ($line in Get-Content -LiteralPath $EnvFile) {
        if ($line -match '^\s*VM_SUDO_PW_HASH\s*=\s*(.+)$') {
            $sudoPwHash = $Matches[1].Trim().Trim('"').Trim("'")
            break
        }
    }
}

function Write-Utf8NoBom([string]$path, [string]$content) {
    $lf = $content -replace "`r`n", "`n"
    [System.IO.File]::WriteAllText($path, $lf, [System.Text.UTF8Encoding]::new($false))
}

# Build cloud-init NoCloud FAT32 disk image and convert to VMDK
New-VHD -Path $seedVhdx -SizeBytes 40MB -Fixed | Out-Null
$mounted = $false
try {
    $disk = Mount-VHD -Path $seedVhdx -Passthru | Get-Disk
    $mounted = $true
    Initialize-Disk -Number $disk.Number -PartitionStyle MBR -PassThru | Out-Null
    $part = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter
    $dl = $part.DriveLetter
    Format-Volume -Partition $part -FileSystem FAT32 -NewFileSystemLabel "cidata" -Confirm:$false | Out-Null

    $root = "${dl}:\"
    $metaData = "instance-id: $VmName`nlocal-hostname: $VmName`n"
    $pwLines = if ($sudoPwHash) { "    lock_passwd: false`n    passwd: `"$sudoPwHash`"`n" } else { "" }

    $userData = @"
#cloud-config
hostname: $VmName
fqdn: $VmName.phamtrihien.cloud
manage_etc_hosts: true
users:
  - name: phamtrihien
    groups: [adm, sudo]
    shell: /bin/bash
    sudo: ["ALL=(ALL) NOPASSWD:ALL"]
    ssh_authorized_keys:
      - $sshPubKey
${pwLines}ssh_pwauth: false
disable_root: true
package_update: false
growpart:
  mode: auto
  devices: ['/']
resize_rootfs: true
"@ + "`n"

    $netCfg = @"
version: 2
ethernets:
  eth-host:
    match:
      macaddress: "$VmMac"
    set-name: eth-host
    dhcp4: false
    addresses:
      - $VmIp/24
    routes:
      - to: default
        via: $VmGateway
    nameservers:
      addresses: [1.1.1.1, 8.8.8.8]
"@ + "`n"

    Write-Utf8NoBom (Join-Path $root "meta-data") $metaData
    Write-Utf8NoBom (Join-Path $root "user-data") $userData
    Write-Utf8NoBom (Join-Path $root "network-config") $netCfg
}
finally {
    if ($mounted) {
        Dismount-VHD -Path $seedVhdx -ErrorAction SilentlyContinue
    }
}

& $qemu convert -f vhdx -O vmdk -o adapter_type=lsilogic,subformat=monolithicSparse $seedVhdx $seedVmdk
if ($LASTEXITCODE -ne 0) { throw "qemu-img convert failed for cidata VMDK" }
Remove-Item -LiteralPath $seedVhdx -Force

$vmx = @"
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "21"
virtualHW.productCompatibility = "hosted"
displayName = "$VmName"
guestOS = "ubuntu-64"
firmware = "efi"
numvcpus = "$Vcpus"
cpuid.coresPerSocket = "$Vcpus"
memsize = "$MemoryMB"
vhv.enable = "TRUE"
mce.enable = "TRUE"
vcpu.hotadd = "FALSE"
mem.hotadd = "FALSE"
sata0.present = "TRUE"
sata0:0.present = "TRUE"
sata0:0.fileName = "$VmName.vmdk"
sata0:1.present = "TRUE"
sata0:1.fileName = "cidata.vmdk"
ethernet0.present = "TRUE"
ethernet0.connectionType = "nat"
ethernet0.virtualDev = "vmxnet3"
ethernet0.addressType = "static"
ethernet0.address = "$VmMac"
ethernet0.startConnected = "TRUE"
pciBridge0.present = "TRUE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge4.functions = "8"
pciBridge5.present = "TRUE"
pciBridge5.virtualDev = "pcieRootPort"
pciBridge5.functions = "8"
pciBridge6.present = "TRUE"
pciBridge6.virtualDev = "pcieRootPort"
pciBridge6.functions = "8"
pciBridge7.present = "TRUE"
pciBridge7.virtualDev = "pcieRootPort"
pciBridge7.functions = "8"
vmci0.present = "TRUE"
hpet0.present = "TRUE"
floppy0.present = "FALSE"
tools.syncTime = "TRUE"
"@ + "`n"

Write-Utf8NoBom $vmxPath $vmx
Write-Output "PROVISIONED_VMWARE_VM=$vmxPath | VMDK=$osVmdk | Size_GB=$([math]::Round((Get-Item $osVmdk).Length/1GB, 3))"
