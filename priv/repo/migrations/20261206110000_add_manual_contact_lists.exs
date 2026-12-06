defmodule Keila.Repo.Migrations.AddManualContactLists do
  use Ecto.Migration

  def change do
    alter table(:contacts_segments) do
      add :kind, :string, null: false, default: "dynamic"
    end

    create constraint(:contacts_segments, :contacts_segments_kind,
             check: "kind IN ('dynamic', 'manual')"
           )

    create unique_index(:contacts_segments, [:project_id, "lower(name)"],
             where: "kind = 'manual'",
             name: :contacts_manual_lists_name_index
           )
  end
end
