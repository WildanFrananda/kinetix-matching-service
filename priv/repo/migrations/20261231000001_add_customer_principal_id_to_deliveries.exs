defmodule KinetixMatching.Repo.Migrations.AddCustomerPrincipalIdToDeliveries do
  use Ecto.Migration

  def change do
    alter table(:deliveries) do
      add(:customer_principal_id, :string, size: 128)
    end
  end
end
