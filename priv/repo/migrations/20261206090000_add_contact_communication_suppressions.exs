defmodule Keila.Repo.Migrations.AddContactCommunicationSuppressions do
  use Ecto.Migration

  def change do
    create table(:contact_communication_suppressions) do
      # Deliberately no contact FK: deleting a contact must not remove its suppression.
      add :project_id, :bigint, null: false
      add :email, :text, null: false
      add :reason, :text, null: false
      timestamps()
    end

    create unique_index(:contact_communication_suppressions, [:project_id, :email])
    create index(:contact_communication_suppressions, [:email])
  end
end
