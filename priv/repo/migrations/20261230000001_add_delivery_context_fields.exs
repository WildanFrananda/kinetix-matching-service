defmodule KinetixMatching.Repo.Migrations.AddDeliveryContextFields do
  use Ecto.Migration

  def change do
    alter table(:deliveries) do
      add(:pickup_address, :string, size: 500)
      add(:dropoff_address, :string, size: 500)
      add(:merchant_store_name, :string, size: 255)
      add(:recipient_name, :string, size: 128)
      add(:shipping_service_tier, :string, size: 50)
      add(:shipping_fee_minor, :bigint)
      add(:shipping_fee_currency, :string, size: 8)
    end

    create(
      constraint(:deliveries, :deliveries_shipping_fee_minor_non_negative,
        check: "shipping_fee_minor IS NULL OR shipping_fee_minor >= 0"
      )
    )

    create(index(:deliveries, [:courier_principal_id, :id]))
  end
end
