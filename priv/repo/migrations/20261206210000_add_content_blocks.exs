defmodule Keila.Repo.Migrations.AddContentBlocks do
  use Ecto.Migration

  def change do
    create table(:templates_content_blocks) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :key, :text, null: false
      add :mjml_body, :text, null: false
      add :json_body, :map
      add :lock_version, :integer, null: false, default: 1
      timestamps()
    end

    create unique_index(:templates_content_blocks, [:project_id, :key])

    alter table(:mailings_campaigns) do
      add :content_blocks_snapshot, :map
    end
  end
end
