class Clusters::InstallComponents
  extend LightService::Action

  expects :cluster, :kubectl, :connection

  executed do |context|
    cluster = context.cluster
    kubectl = context.kubectl

    cluster.cluster_packages.find_each do |package|
      definition = package.definition
      next unless definition
      next if package.installed?

      package.installing!
      cluster.info("Installing #{definition['display_name']}...", color: :yellow)

      begin
        installer = package.installer
        installer.install!(kubectl)
        package.installed!
        cluster.success("#{definition['display_name']} installed successfully")
      rescue StandardError => e
        package.failed_with!(e)
        cluster.error("#{definition['display_name']} failed to install: #{e.message}")
        context.fail!(e.message)
      end
    end
  end
end
