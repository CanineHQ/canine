class AddDiskSizeToAgentComputers < ActiveRecord::Migration[7.2]
  def change
    add_column :agent_computers, :disk_size, :string, default: "60Gi", null: false
  end
end
