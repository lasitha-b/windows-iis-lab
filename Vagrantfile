# -*- mode: ruby -*-
# vi: set ft=ruby :
#
# WinLab: two Windows Server 2022 IIS servers on KVM/libvirt.
#
#   vm01  baseline  IIS + ASP.NET 4.x + .NET 4.8 + sample app, unpatched
#   vm02  updated   identical build + Microsoft security updates
#
# Settings: config/lab.yml (VMs), config/lab.env + config/local.env (box, credentials, libvirt).
# Day-to-day use goes through ./lab (phased provisioning + KVM snapshots), but
# plain `vagrant up` also works and provisions everything in one go.
#
# Provisioner names (for `vagrant provision --provision-with <names>`):
#   prepare upload-scripts upload-app bootstrap dotnet iis app      configuration phase
#   updates-1..N updates-scan verify-app inventory                   patch + report phase

require 'yaml'
require 'fileutils'

ENV['VAGRANT_DEFAULT_PROVIDER'] ||= 'libvirt'

ROOT = File.expand_path(__dir__)

# ------------------------------------------------------------------ configuration
module WinLab
  CONFIG_PHASE = %w[prepare upload-scripts upload-app bootstrap dotnet iis app].freeze
  REPORT_FILES = %w[inventory.json verification.json inventory.html hotfixes.csv
                    features.csv update-history.csv logs.zip].freeze

  def self.load_env(path)
    return {} unless File.file?(path)

    File.readlines(path, chomp: true).each_with_object({}) do |line, env|
      line = line.strip
      next if line.empty? || line.start_with?('#')

      key, value = line.split('=', 2)
      next if value.nil?

      value = value.strip
      value = value[1..-2] if value.length >= 2 && %w[" '].include?(value[0]) && value[-1] == value[0]
      env[key.strip] = value
    end
  end

  def self.ovmf_code(env)
    return env['OVMF_CODE'] unless env['OVMF_CODE'].to_s.empty?

    candidates = %w[
      /usr/share/edk2/ovmf/OVMF_CODE.fd
      /usr/share/edk2/x64/OVMF_CODE.4m.fd
      /usr/share/OVMF/OVMF_CODE_4M.fd
      /usr/share/OVMF/OVMF_CODE.fd
      /usr/share/edk2-ovmf/x64/OVMF_CODE.fd
    ]
    found = candidates.find { |p| File.file?(p) }
    abort 'WinLab: no OVMF UEFI firmware found; install edk2-ovmf or set OVMF_CODE in config/local.env' unless found
    found
  end

  # PowerShell command line for a provisioning script copied to C:\lab\scripts.
  def self.ps(script, args = {})
    argv = args.map do |k, v|
      case v
      when true then "-#{k}"
      when false, nil then nil
      when Integer then "-#{k} #{v}"
      else "-#{k} '#{v.to_s.gsub("'", "''")}'"
      end
    end.compact.join(' ')
    "& 'C:\\lab\\scripts\\#{script}' #{argv}; exit $LASTEXITCODE"
  end

  def self.download_reports(machine, name, reports_dir)
    dest = File.join(reports_dir, name)
    FileUtils.mkdir_p(dest)
    got = []
    REPORT_FILES.each do |f|
      begin
        machine.communicate.download("C:/lab/reports/#{name}/#{f}", File.join(dest, f))
        got << f
      rescue StandardError => e
        machine.ui.detail("report #{f} not available yet (#{e.class})") if f == 'inventory.json'
      end
    end
    machine.ui.success("WinLab: #{got.size} report file(s) copied to reports/#{name}/") unless got.empty?
    !got.empty?
  end

  def self.compare_reports(ui, reports_dir, baseline, updated)
    a = File.join(reports_dir, baseline, 'inventory.json')
    b = File.join(reports_dir, updated, 'inventory.json')
    return unless File.file?(a) && File.file?(b)

    script = File.join(ROOT, 'host', 'compare-inventory.py')
    ok = system('python3', script, '--reports', reports_dir, '--baseline', baseline, '--updated', updated)
    ui.warn('WinLab: inventory comparison failed (see output above)') unless ok
  end
end

ENV_CFG  = WinLab.load_env(File.join(ROOT, 'config', 'lab.env'))
           .merge(WinLab.load_env(File.join(ROOT, 'config', 'local.env')))
LAB      = YAML.safe_load(File.read(File.join(ROOT, 'config', 'lab.yml')))
DEFAULTS = LAB.fetch('defaults', {})
UPDATES  = LAB.fetch('updates', {})
REPORTS  = LAB.fetch('reports', {})

BOX_NAME    = ENV_CFG.fetch('BOX_NAME', 'winlab/win2022-eval')
WIN_USER    = ENV_CFG.fetch('WIN_USERNAME', 'vagrant')
WIN_PASS    = ENV_CFG.fetch('WIN_PASSWORD', 'vagrant')
TIMEZONE    = ENV_CFG.fetch('WIN_TIMEZONE', 'UTC')
LIBVIRT_URI = ENV_CFG.fetch('LIBVIRT_URI', 'qemu:///system')
POOL        = ENV_CFG.fetch('LIBVIRT_POOL', 'winlab')
REPORTS_DIR = File.join(ROOT, 'reports')
UPDATE_CATEGORIES = Array(UPDATES.fetch('categories', ['Security Updates', 'Critical Updates'])).join(',')
UPDATE_PASSES     = Integer(UPDATES.fetch('passes', 3))

# ------------------------------------------------------------------ machines
Vagrant.configure('2') do |config|
  config.vm.box              = BOX_NAME
  config.vm.box_check_update = false
  config.vm.guest            = :windows
  config.vm.communicator     = 'winrm'
  config.vm.boot_timeout     = 1800
  config.vm.graceful_halt_timeout = 600
  config.vm.synced_folder '.', '/vagrant', disabled: true

  config.winrm.username        = WIN_USER
  config.winrm.password        = WIN_PASS
  config.winrm.transport       = :negotiate # NTLM with message encryption
  config.winrm.basic_auth_only = false
  config.winrm.retry_limit     = 60
  config.winrm.retry_delay     = 10
  config.winrm.timeout         = 3600
  config.winrm.execution_time_limit = 'PT6H' # long Windows Update passes

  config.vm.provider :libvirt do |lv|
    lv.uri               = LIBVIRT_URI
    lv.driver            = 'kvm'
    lv.default_prefix    = 'winlab-'          # domains: winlab-vm01, winlab-vm02
    lv.storage_pool_name = POOL
    lv.machine_type      = 'q35'
    lv.cpu_mode          = 'host-passthrough'
    lv.loader            = WinLab.ovmf_code(ENV_CFG)  # UEFI (OVMF), no Secure Boot
    lv.disk_bus          = 'virtio'
    lv.disk_driver cache: 'writeback', discard: 'unmap', detect_zeroes: 'unmap'
    lv.nic_model_type    = 'virtio'
    lv.video_type        = 'vga'
    lv.graphics_type     = 'vnc'
    lv.graphics_ip       = '127.0.0.1'
    lv.input type: 'tablet', bus: 'usb'
    lv.channel type: 'unix', target_name: 'org.qemu.guest_agent.0', target_type: 'virtio'
    lv.clock_offset = 'utc'
    lv.clock_timer name: 'hypervclock', present: 'yes'
    lv.hyperv_feature name: 'relaxed',   state: 'on'
    lv.hyperv_feature name: 'vapic',     state: 'on'
    lv.hyperv_feature name: 'spinlocks', state: 'on', retries: '8191'

    # Management network: NAT (outbound only), defined by ./lab host-setup.
    lv.management_network_name    = 'winlab-nat'
    lv.management_network_address = '10.77.0.0/24'
    lv.management_network_keep    = true
  end

  LAB.fetch('vms').each do |vm|
    name      = vm.fetch('name')
    role      = vm.fetch('role')
    cpus      = Integer(vm.fetch('cpus', DEFAULTS.fetch('cpus', 2)))
    memory    = Integer(vm.fetch('memory_mb', DEFAULTS.fetch('memory_mb', 4096)))
    disk_gb   = Integer(vm.fetch('disk_gb', DEFAULTS.fetch('disk_gb', 60)))
    port      = Integer(vm.fetch('http_port', DEFAULTS.fetch('http_port', 8080)))
    harden    = vm.fetch('harden_winrm', DEFAULTS.fetch('harden_winrm', true))
    no_ie_esc = vm.fetch('disable_ie_esc', DEFAULTS.fetch('disable_ie_esc', true))
    updates   = vm.fetch('install_updates', false)

    config.vm.define name do |node|
      node.vm.hostname = vm.fetch('hostname')

      # Isolated lab network (host <-> VMs only). Windows takes the reserved
      # address via DHCP, so Vagrant does not configure the NIC (auto_config off).
      node.vm.network :private_network,
                      ip: vm.fetch('lab_ip'),
                      auto_config: false,
                      libvirt__network_name: 'winlab-lab',
                      libvirt__mac: vm.fetch('lab_mac').downcase,
                      libvirt__forward_mode: 'none',
                      libvirt__dhcp_enabled: true,
                      libvirt__always_destroy: false

      node.vm.provider :libvirt do |lv|
        lv.cpus                   = cpus
        lv.memory                 = memory
        lv.machine_virtual_size   = disk_gb
        lv.management_network_mac = vm.fetch('mgmt_mac').downcase
        # Per-VM UEFI variable store; libvirt creates it from the OVMF template.
        lv.nvram       = "/var/lib/libvirt/qemu/nvram/winlab-#{name}_VARS.fd"
        lv.title       = "WinLab #{name} (#{role})"
        lv.description = "WinLab #{role} server #{vm.fetch('hostname')}, lab IP #{vm.fetch('lab_ip')}"
      end

      # ---------------------------------------------------- configuration phase
      node.vm.provision 'prepare', type: 'shell',
        inline: "New-Item -ItemType Directory -Force -Path C:\\lab | Out-Null; " \
                "Remove-Item -Recurse -Force C:\\lab\\scripts, C:\\lab\\application -ErrorAction SilentlyContinue; exit 0"
      node.vm.provision 'upload-scripts', type: 'file',
        source: File.join(ROOT, 'scripts'), destination: 'C:/lab/scripts'
      node.vm.provision 'upload-app', type: 'file',
        source: File.join(ROOT, 'application'), destination: 'C:/lab/application'
      node.vm.provision 'bootstrap', type: 'shell',
        inline: WinLab.ps('bootstrap.ps1', Role: role, VmName: name, TimeZone: TIMEZONE,
                                           HardenWinRM: harden, DisableIEEsc: no_ie_esc)
      node.vm.provision 'dotnet', type: 'shell', inline: WinLab.ps('install-dotnet.ps1')
      node.vm.provision 'iis',    type: 'shell', inline: WinLab.ps('install-iis.ps1')
      node.vm.provision 'app',    type: 'shell',
        inline: WinLab.ps('configure-iis.ps1', Port: port, Role: role)

      # ---------------------------------------------------- patch + report phase
      # Same provisioner names on every VM so `--provision-with` lists work for
      # all of them; baseline VMs skip the passes (and do not reboot).
      (1..UPDATE_PASSES).each do |pass|
        if updates
          node.vm.provision "updates-#{pass}", type: 'shell', reboot: true,
            inline: WinLab.ps('install-updates.ps1', Pass: pass, Categories: UPDATE_CATEGORIES)
        else
          node.vm.provision "updates-#{pass}", type: 'shell',
            inline: "Write-Host '    [SKIP] updates-#{pass}: #{name} is a #{role} server (install_updates: false)'"
        end
      end
      # Both roles: record which applicable updates are (still) missing.
      node.vm.provision 'updates-scan', type: 'shell',
        inline: WinLab.ps('install-updates.ps1', ReportOnly: true, Categories: UPDATE_CATEGORIES)
      node.vm.provision 'verify-app', type: 'shell',
        inline: WinLab.ps('configure-iis.ps1', Port: port, Role: role, VerifyOnly: true)
      node.vm.provision 'inventory', type: 'shell',
        inline: WinLab.ps('collect-inventory.ps1', Role: role, VmName: name, Port: port)

      # Copy reports to ./reports/<vm>/ and compare once both exist.
      node.trigger.after [:up, :provision] do |t|
        t.name = "WinLab: collect reports from #{name}"
        t.ruby do |env, machine|
          if machine.communicate.ready?
            WinLab.download_reports(machine, name, REPORTS_DIR)
            WinLab.compare_reports(env.ui, REPORTS_DIR,
                                   REPORTS.fetch('baseline', 'vm01'), REPORTS.fetch('updated', 'vm02'))
          end
        end
      end
    end
  end
end
