defmodule KinetixMatching.Dispatch.Delivery do
  @moduledoc """
  Ecto schema for a delivery job (`deliveries` table) — a Pure Data Object (PODO).
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias KinetixMatching.Dispatch.Proof
  alias KinetixMatching.Types

  @type status :: :pending | :assigned | :picked_up | :delivered | :cancelled

  @type t :: %__MODULE__{
          __meta__: Ecto.Schema.Metadata.t(),
          id: Types.id() | nil,
          pickup_latitude: Types.latitude() | nil,
          pickup_longitude: Types.longitude() | nil,
          dropoff_latitude: Types.latitude() | nil,
          dropoff_longitude: Types.longitude() | nil,
          weight_kg: non_neg_integer() | nil,
          status: status() | nil,
          courier_principal_id: Types.principal_id() | nil,
          order_number: String.t() | nil,
          merchant_principal_id: String.t() | nil,
          customer_principal_id: String.t() | nil,
          awb_number: String.t() | nil,
          pickup_address: String.t() | nil,
          dropoff_address: String.t() | nil,
          merchant_store_name: String.t() | nil,
          recipient_name: String.t() | nil,
          shipping_service_tier: String.t() | nil,
          shipping_fee_minor: non_neg_integer() | nil,
          shipping_fee_currency: String.t() | nil,
          pod_photo_url: String.t() | nil,
          pod_signature: String.t() | nil,
          delivered_at: DateTime.t() | nil,
          event_sequence: non_neg_integer(),
          delivery_reported_at: DateTime.t() | nil,
          delivery_report_attempts: non_neg_integer(),
          delivery_report_next_at: DateTime.t() | nil,
          delivery_report_error: String.t() | nil,
          assigned_at: DateTime.t() | nil,
          inserted_at: DateTime.t() | nil,
          updated_at: DateTime.t() | nil
        }

  @type changeset :: Ecto.Changeset.t(t())

  @statuses [:pending, :assigned, :picked_up, :delivered, :cancelled]

  @required_fields [
    :pickup_latitude,
    :pickup_longitude,
    :dropoff_latitude,
    :dropoff_longitude
  ]

  schema "deliveries" do
    field(:pickup_latitude, :float)
    field(:pickup_longitude, :float)
    field(:dropoff_latitude, :float)
    field(:dropoff_longitude, :float)
    field(:weight_kg, :integer, default: 0)
    field(:status, Ecto.Enum, values: @statuses, default: :pending)
    field(:courier_principal_id, :string)
    field(:assigned_at, :utc_datetime_usec)
    field(:order_number, :string)
    field(:merchant_principal_id, :string)
    field(:customer_principal_id, :string)
    field(:awb_number, :string)
    field(:pickup_address, :string)
    field(:dropoff_address, :string)
    field(:merchant_store_name, :string)
    field(:recipient_name, :string)
    field(:shipping_service_tier, :string)
    field(:shipping_fee_minor, :integer)
    field(:shipping_fee_currency, :string)
    field(:pod_photo_url, :string)
    field(:pod_signature, :string)
    field(:delivered_at, :utc_datetime_usec)
    field(:event_sequence, :integer, default: 0)
    field(:delivery_reported_at, :utc_datetime_usec)
    field(:delivery_report_attempts, :integer, default: 0)
    field(:delivery_report_next_at, :utc_datetime_usec)
    field(:delivery_report_error, :string)

    timestamps(type: :utc_datetime_usec)
  end

  @spec statuses() :: [status(), ...]
  def statuses, do: @statuses

  @spec changeset(t(), map()) :: changeset()
  def changeset(%__MODULE__{} = order, attrs) do
    order
    |> cast(
      attrs,
      @required_fields ++
        [
          :weight_kg,
          :merchant_principal_id,
          :customer_principal_id,
          :order_number,
          :awb_number,
          :pickup_address,
          :dropoff_address,
          :merchant_store_name,
          :recipient_name,
          :shipping_service_tier,
          :shipping_fee_minor,
          :shipping_fee_currency
        ]
    )
    |> validate_required(@required_fields)
    |> validate_coordinate(:pickup_latitude, -90, 90)
    |> validate_coordinate(:pickup_longitude, -180, 180)
    |> validate_coordinate(:dropoff_latitude, -90, 90)
    |> validate_coordinate(:dropoff_longitude, -180, 180)
    |> validate_number(:weight_kg, greater_than_or_equal_to: 0, less_than_or_equal_to: 5_000)
    |> validate_length(:customer_principal_id, max: 128)
    |> validate_length(:pickup_address, max: 500)
    |> validate_length(:dropoff_address, max: 500)
    |> validate_length(:merchant_store_name, max: 255)
    |> validate_length(:recipient_name, max: 128)
    |> validate_length(:shipping_service_tier, max: 50)
    |> validate_number(:shipping_fee_minor, greater_than_or_equal_to: 0)
    |> validate_length(:shipping_fee_currency, max: 8)
    |> check_constraint(:pickup_latitude, name: :deliveries_pickup_latitude_range)
    |> check_constraint(:dropoff_latitude, name: :deliveries_dropoff_latitude_range)
    |> check_constraint(:shipping_fee_minor,
      name: :deliveries_shipping_fee_minor_non_negative
    )
    |> unique_constraint(:order_number)
    |> unique_constraint(:awb_number)
  end

  @awb_prefix "KNX"

  @spec issue_awb() :: String.t()
  def issue_awb do
    day = Date.utc_today() |> Date.to_iso8601(:basic)
    suffix = 8 |> :crypto.strong_rand_bytes() |> Base.encode32(padding: false)

    "#{@awb_prefix}-#{day}-#{suffix}"
  end

  @max_pod_photo_url 2_048
  @max_pod_signature 65_536

  @spec pod_changeset(t(), map()) :: changeset()
  def pod_changeset(%__MODULE__{} = order, attrs) do
    order
    |> cast(attrs, [:pod_photo_url, :pod_signature])
    |> validate_length(:pod_photo_url, max: @max_pod_photo_url)
    |> validate_length(:pod_signature, max: @max_pod_signature)
    |> validate_change(:pod_photo_url, &validate_photo_reference/2)
    |> validate_change(:pod_signature, &validate_signature_reference/2)
  end

  @spec delivery_changeset(t(), map(), DateTime.t()) :: changeset()
  def delivery_changeset(%__MODULE__{} = order, attrs, delivered_at) do
    order
    |> pod_changeset(attrs)
    |> validate_required([:pod_photo_url, :pod_signature])
    |> put_change(:delivered_at, delivered_at)
    |> put_change(:delivery_report_next_at, report_due_at(order, delivered_at))
  end

  @spec report_due_at(t(), DateTime.t()) :: DateTime.t() | nil
  defp report_due_at(%__MODULE__{order_number: nil}, _delivered_at), do: nil
  defp report_due_at(%__MODULE__{}, delivered_at), do: delivered_at

  @spec validate_photo_reference(atom(), String.t()) :: [{atom(), String.t()}]
  defp validate_photo_reference(field, value) do
    case URI.new(value) do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        []

      _not_a_fetchable_url ->
        [{field, "must be an http or https URL naming where the photo is stored"}]
    end
  end

  @spec validate_signature_reference(atom(), String.t()) :: [{atom(), String.t()}]
  defp validate_signature_reference(field, value) do
    if Proof.signature_reference?(value) do
      []
    else
      [{field, "must be a data: URI carrying the signature as a base64 PNG"}]
    end
  end

  @spec validate_coordinate(changeset(), atom(), number(), number()) :: changeset()
  defp validate_coordinate(changeset, field, min, max) do
    validate_number(
      changeset,
      field,
      greater_than_or_equal_to: min,
      less_than_or_equal_to: max
    )
  end
end
