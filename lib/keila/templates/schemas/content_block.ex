defmodule Keila.Templates.ContentBlock do
  use Keila.Schema, prefix: "cb"
  alias Keila.Projects.Project

  schema "templates_content_blocks" do
    field :name, :string
    field :key, :string
    field :mjml_body, :string
    field :json_body, :map
    field :lock_version, :integer, default: 1
    belongs_to :project, Project, type: Project.Id
    timestamps()
  end

  def changeset(block, params) do
    fields =
      if block.id,
        do: [:name, :mjml_body, :json_body],
        else: [:name, :key, :mjml_body, :json_body]

    block
    |> cast(params, fields)
    |> validate_required([:project_id, :name, :key, :mjml_body])
    |> validate_length(:name, max: 100)
    |> validate_length(:key, max: 50)
    |> validate_format(:key, ~r/\A[a-z][a-z0-9_]*\z/)
    |> validate_length(:mjml_body, max: 200_000)
    |> validate_change(:mjml_body, fn :mjml_body, body ->
      cond do
        Keila.Templates.ContentBlocks.keys(body) != [] ->
          [mjml_body: "Inhaltsblöcke dürfen keine weiteren globalen Blöcke enthalten."]

        is_nil(Keila.Templates.ContentBlocks.fragment(body)) ->
          [mjml_body: "Der Block benötigt einen gültigen MJML-Inhalt."]

        true ->
          []
      end
    end)
    |> unique_constraint([:project_id, :key])
  end
end

defimpl Keila.Mailings.Renderable, for: Keila.Templates.ContentBlock do
  def to_input(block, contact, assigns) do
    %Keila.Mailings.Renderer.Input{
      type: :mjml,
      subject: block.name,
      mjml_body: block.mjml_body,
      contact: contact,
      assigns: assigns
    }
  end
end
