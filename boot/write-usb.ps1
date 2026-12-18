<#
.SYNOPSIS
  Write the TW220 USB image to a USB drive raw, then verify it by reading it back.

.DESCRIPTION
  Rufus/Etcher can fail with "write error" once the image's EFI partition is on the
  stick: Windows mounts it and then refuses raw writes to the sectors under it.
  This script clears the partition table, writes the image with its first MiB
  (the GPT) last so Windows sees no partitions mid-write, then reads the drive
  back and compares it block by block.

  Run from an elevated PowerShell:
    powershell -ExecutionPolicy Bypass -File boot\write-usb.ps1 -DiskNumber 2
  Add -VerifyOnly to only read the drive back and compare (writes nothing).

  Only USB disks are accepted; system and boot disks are refused. Everything on
  the chosen disk is erased, after you type ERASE.

  Unattended: -ConfirmUniqueId <the disk's Get-Disk UniqueId> replaces the typed
  ERASE (the write only starts if it matches exactly), and -NoPause skips the
  final "Press Enter".

.PARAMETER Image
  Path to the uncompressed .img file (e.g. \\wsl.localhost\<distro>\home\<user>\rk\tw220-omarchy.img).
#>
param(
	[Parameter(Mandatory)] [int] $DiskNumber,
	[switch] $VerifyOnly,
	[Parameter(Mandatory)] [string] $Image,
	[string] $Log   = "$env:USERPROFILE\Downloads\tw220-write-usb.log",
	[string] $ConfirmUniqueId,
	[switch] $NoPause
)
$ErrorActionPreference = 'Stop'
Start-Transcript -Path $Log -Force | Out-Null
try {
	$admin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
	if (-not $admin) { throw 'Run this from an elevated (Administrator) PowerShell.' }

	$img = Get-Item -LiteralPath $Image
	$disk = Get-Disk -Number $DiskNumber
	"Image : $($img.FullName)  ($([math]::Round($img.Length/1GB,2)) GiB)"
	"Disk  : #$DiskNumber $($disk.FriendlyName)  bus=$($disk.BusType)  $([math]::Round($disk.Size/1GB,2)) GiB"

	if ($disk.BusType -ne 'USB')            { throw "Disk $DiskNumber is not a USB disk ($($disk.BusType)); refusing." }
	if ($disk.IsSystem -or $disk.IsBoot)    { throw "Disk $DiskNumber is a system/boot disk; refusing." }
	if ($disk.Size -lt $img.Length)         { throw 'Disk is smaller than the image.' }
	if ($img.Length % 512)                  { throw 'Image size is not a multiple of 512 bytes.' }

	if (-not $VerifyOnly) {
	if ($ConfirmUniqueId) {
		if ($disk.UniqueId -cne $ConfirmUniqueId) { throw "Disk $DiskNumber UniqueId '$($disk.UniqueId)' does not match -ConfirmUniqueId; refusing." }
		"Confirmed by UniqueId: $($disk.UniqueId)"
	} else {
		$answer = Read-Host "Everything on '$($disk.FriendlyName)' will be erased. Type ERASE to continue"
		if ($answer -cne 'ERASE') { throw 'Cancelled.' }
	}

	# Removable sticks can't be set offline. Instead: wipe the partition table so
	# Windows has nothing to mount, write everything except the first MiB (which
	# holds the GPT) so no partitions appear mid-write, and write that MiB last.
	'Clearing the partition table (unmounts its volumes)...'
	if ($disk.IsReadOnly) { Set-Disk -Number $DiskNumber -IsReadOnly $false }
	if ($disk.PartitionStyle -ne 'RAW') { Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false }
	Update-HostStorageCache
	}

	$chunk = 4MB
	$head  = 1MB
	$buf   = New-Object byte[] $chunk
	$back  = New-Object byte[] $chunk
	$src   = [IO.File]::OpenRead($img.FullName)
	$dev   = New-Object IO.FileStream("\\.\PhysicalDrive$DiskNumber", [IO.FileMode]::Open, $(if ($VerifyOnly) { [IO.FileAccess]::Read } else { [IO.FileAccess]::ReadWrite }), [IO.FileShare]::ReadWrite, $chunk, [IO.FileOptions]::WriteThrough)
	try {
		if (-not $VerifyOnly) {
		# Zero the first and last MiB so no old partition table (primary or backup) survives.
		$zero = New-Object byte[] $head
		$dev.Position = 0;                 $dev.Write($zero, 0, $head)
		$dev.Position = $disk.Size - $head; $dev.Write($zero, 0, $head)
		$dev.Flush()

		'Writing (partition table last)...'
		$src.Position = $head; $dev.Position = $head
		$sw = [Diagnostics.Stopwatch]::StartNew(); $done = [long]$head
		while (($n = $src.Read($buf, 0, $chunk)) -gt 0) {
			if ($n % 512) { $n += 512 - ($n % 512) }   # pad a short tail read to a whole sector
			$dev.Write($buf, 0, $n); $done += $n
			if ((($done - $head) % 1GB) -eq 0) { "  written {0:N0} MiB" -f ($done/1MB) }
			if ((($done - $head) / $chunk) % 64 -eq 0) {
				Write-Progress -Activity 'Writing' -PercentComplete ([int](100*$done/$img.Length)) -Status ("{0:N0} MiB  {1:N1} MiB/s" -f ($done/1MB), (($done-$head)/1MB/$sw.Elapsed.TotalSeconds))
			}
		}
		$dev.Flush()
		$src.Position = 0; $n = $src.Read($buf, 0, $head)
		$dev.Position = 0; $dev.Write($buf, 0, $head)
		$dev.Flush()
		"Wrote $([math]::Round($done/1MB)) MiB in $([int]$sw.Elapsed.TotalSeconds) s"
		}

		'Verifying (read back and compare)...'
		$sha = [Security.Cryptography.SHA256]::Create()
		$src.Position = 0; $dev.Position = 0; $done = 0L
		while (($n = $src.Read($buf, 0, $chunk)) -gt 0) {
			$m = $n; if ($m % 512) { $m += 512 - ($m % 512) }
			$r = 0; while ($r -lt $m) { $k = $dev.Read($back, $r, $m - $r); if ($k -le 0) { throw "Short read at $done" }; $r += $k }
			if ([BitConverter]::ToString($sha.ComputeHash($buf, 0, $n)) -ne [BitConverter]::ToString($sha.ComputeHash($back, 0, $n))) {
				throw ("Verify FAILED in the 4 MiB block at byte {0:N0}: the drive did not keep what was written (bad or counterfeit stick?)" -f $done)
			}
			$done += $n
			if (($done % 1GB) -eq 0) { "  verified {0:N0} MiB" -f ($done/1MB) }
			if (($done / $chunk) % 64 -eq 0) { Write-Progress -Activity 'Verifying' -PercentComplete ([int](100*$done/$img.Length)) }
		}
		'Verify OK: the drive matches the image.'
	} finally { $dev.Dispose(); $src.Dispose() }

	'Done. Eject the drive and boot the tablet from it (BRINGUP.md section C).'
} catch {
	Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
	$global:LASTEXITCODE = 1
} finally {
	Stop-Transcript | Out-Null
	if (-not $NoPause) { Read-Host 'Press Enter to close' }
}
