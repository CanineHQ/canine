class AddDefaultAccountToUsers < ActiveRecord::Migration[7.2]
  def change
    add_reference :users, :default_account,
                  foreign_key: { to_table: :accounts, on_delete: :nullify },
                  index: true,
                  null: true
  end
end
