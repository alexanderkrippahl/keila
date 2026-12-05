defmodule Keila.Repo.Migrations.AddCampaignAttachments do
  use Ecto.Migration

  def change do
    create table(:mailings_campaign_attachments) do
      add :campaign_id, references(:mailings_campaigns, on_delete: :delete_all), null: false
      add :filename, :string, null: false
      add :content_type, :string, null: false
      add :size, :bigint, null: false
      add :sha256, :string, size: 64, null: false
      add :storage_key, :string, null: false
      add :position, :integer, null: false
      timestamps()
    end

    create unique_index(:mailings_campaign_attachments, [:storage_key])
    create unique_index(:mailings_campaign_attachments, [:campaign_id, :position])

    create constraint(:mailings_campaign_attachments, :attachment_size_nonnegative,
             check: "size >= 0"
           )

    create constraint(:mailings_campaign_attachments, :attachment_position_nonnegative,
             check: "position >= 0"
           )
  end
end
