# -----------------------------------------------------------------------------
# WinLab: Windows Server 2022 (evaluation) Vagrant base image for libvirt.
#
# Do not run directly; use `./lab box`, which renders autounattend.xml, picks
# the OVMF firmware and passes every variable below.
#
# Flow: boot the eval ISO under UEFI -> unattended install (autounattend.xml on
# a second CD with the VirtIO drivers) -> first logon enables WinRM -> Packer
# runs the image scripts -> shutdown -> compacted qcow2 (box.img).
# -----------------------------------------------------------------------------
packer {
  required_plugins {
    qemu = {
      version = ">= 1.1.0"
      source  = "github.com/hashicorp/qemu"
    }
  }
}

variable "iso_path" {
  type        = string
  description = "Local path of the Windows Server 2022 evaluation ISO."
}

variable "iso_checksum" {
  type        = string
  default     = "none"
  description = "sha256:<hash> of the ISO (computed by ./lab media)."
}

variable "cd_dir" {
  type        = string
  description = "Directory with the rendered autounattend.xml and setup-winrm.ps1."
}

variable "virtio_dir" {
  type        = string
  description = "Directory named 'virtio-win' with the VirtIO driver subset."
}

variable "output_dir" {
  type = string
}

variable "disk_size_gb" {
  type    = number
  default = 60
}

variable "cpus" {
  type    = number
  default = 4
}

variable "memory_mb" {
  type    = number
  default = 6144
}

variable "winrm_username" {
  type    = string
  default = "vagrant"
}

variable "winrm_password" {
  type      = string
  sensitive = true
}

variable "image_index" {
  type    = string
  default = "2"
}

variable "ovmf_code" {
  type = string
}

variable "ovmf_vars" {
  type = string
}

variable "qemu_binary" {
  type        = string
  default     = "qemu-system-x86_64"
  description = "RHEL/Rocky ship QEMU as /usr/libexec/qemu-kvm."
}

variable "headless" {
  type    = bool
  default = true
}

source "qemu" "win2022" {
  iso_url          = var.iso_path
  iso_checksum     = var.iso_checksum
  output_directory = var.output_dir
  vm_name          = "box.img"
  format           = "qcow2"

  qemu_binary  = var.qemu_binary
  accelerator  = "kvm"
  machine_type = "q35"
  cpu_model    = "host,hv_relaxed,hv_vapic,hv_spinlocks=0x1fff,hv_time"
  cpus         = var.cpus
  memory       = var.memory_mb

  # virtio-blk disk (viostor), trimmed and compacted at the end.
  disk_size          = "${var.disk_size_gb}G"
  disk_interface     = "virtio"
  disk_cache         = "writeback"
  disk_discard       = "unmap"
  disk_detect_zeroes = "unmap"
  disk_compression   = true
  net_device         = "virtio-net"

  # UEFI (OVMF), no Secure Boot.
  efi_boot          = true
  efi_firmware_code = var.ovmf_code
  efi_firmware_vars = var.ovmf_vars

  # Second CD: answer file, first-logon script and VirtIO drivers.
  cd_label = "WINLAB"
  cd_files = [
    "${var.cd_dir}/autounattend.xml",
    "${var.cd_dir}/setup-winrm.ps1",
    var.virtio_dir,
  ]

  headless         = var.headless
  vnc_bind_address = "127.0.0.1"

  # UEFI shows "Press any key to boot from CD or DVD..." for a few seconds.
  boot_wait    = "1s"
  boot_command = ["<spacebar><wait><spacebar><wait><spacebar><wait><spacebar><wait><spacebar><wait><spacebar><wait><spacebar><wait><spacebar><wait><spacebar><wait><spacebar>"]

  communicator   = "winrm"
  winrm_username = var.winrm_username
  winrm_password = var.winrm_password
  winrm_timeout  = "3h"
  winrm_use_ssl  = false
  winrm_insecure = true

  shutdown_command = "shutdown /s /t 5 /f /d p:4:1 /c \"WinLab image build complete\""
  shutdown_timeout = "30m"
}

build {
  name    = "winlab"
  sources = ["source.qemu.win2022"]

  provisioner "powershell" {
    elevated_user     = var.winrm_username
    elevated_password = var.winrm_password
    environment_vars  = ["WINLAB_IMAGE_INDEX=${var.image_index}"]
    scripts           = ["${path.root}/scripts/configure-image.ps1"]
  }

  provisioner "windows-restart" {
    restart_timeout = "30m"
  }

  provisioner "powershell" {
    elevated_user     = var.winrm_username
    elevated_password = var.winrm_password
    scripts           = ["${path.root}/scripts/cleanup-image.ps1"]
  }
}
