defmodule Keila.Mailings.CampaignAttachment do
  @moduledoc "Metadata for a privately stored campaign attachment."
  use Keila.Schema, prefix: "mca"
  alias Keila.Mailings.Campaign

  schema "mailings_campaign_attachments" do
    belongs_to :campaign, Campaign, type: Campaign.Id
    field :filename, :string
    field :content_type, :string
    field :size, :integer
    field :sha256, :string
    field :storage_key, :string
    field :position, :integer
    timestamps()
  end

  @fields [:campaign_id, :filename, :content_type, :size, :sha256, :storage_key, :position]

  def creation_changeset(params) do
    %__MODULE__{}
    |> cast(params, @fields)
    |> validate_required(@fields)
    |> validate_length(:filename, max: 255)
    |> validate_format(:filename, ~r/\A[^\p{C}\/\\]+\z/u)
    |> validate_format(:sha256, ~r/\A[0-9a-f]{64}\z/)
    |> validate_number(:size, greater_than_or_equal_to: 0)
    |> validate_number(:position, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:campaign_id)
    |> unique_constraint(:storage_key)
    |> unique_constraint([:campaign_id, :position])
  end
end
