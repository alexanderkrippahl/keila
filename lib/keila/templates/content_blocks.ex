defmodule Keila.Templates.ContentBlocks do
  use Keila.Repo
  alias Keila.Templates.ContentBlock
  alias Keila.Mailings.{Campaign, CampaignRenderer, Renderer}

  @reference ~r/\{\{\s*blocks\.([a-z][a-z0-9_]*)\s*\}\}/
  @default "<mjml><mj-body width=\"600px\"><mj-section background-color=\"#ffffff\"><mj-column><mj-text font-family=\"Georgia, serif\" color=\"#102044\" font-size=\"16px\">Hier steht dein wiederverwendbarer Inhalt.</mj-text></mj-column></mj-section></mj-body></mjml>"
  def default_body, do: @default

  def list(project_id),
    do: Repo.all(from b in ContentBlock, where: b.project_id == ^project_id, order_by: b.name)

  def get(project_id, id),
    do: Repo.one(from b in ContentBlock, where: b.project_id == ^project_id and b.id == ^id)

  def create(project_id, params) do
    %ContentBlock{project_id: project_id, mjml_body: @default}
    |> ContentBlock.changeset(params)
    |> validate_render()
    |> Repo.insert()
  end

  def update(project_id, %ContentBlock{project_id: project_id} = block, params) do
    block
    |> ContentBlock.changeset(params)
    |> validate_render()
    |> optimistic_lock(:lock_version)
    |> Repo.update(
      stale_error_field: :mjml_body,
      stale_error_message: "Dieser Block wurde inzwischen geändert. Bitte neu laden."
    )
  end

  def editor_data(project_id) do
    Enum.map(
      list(project_id),
      &%{id: &1.id, key: &1.key, name: &1.name, fragment: fragment(&1.mjml_body)}
    )
  end

  def content_map(project_id), do: Map.new(list(project_id), &{&1.key, fragment(&1.mjml_body)})

  def fragment(body) when is_binary(body) do
    case Regex.run(~r/<mj-body\b[^>]*>([\s\S]*?)<\/mj-body>/i, body) do
      [_, fragment] -> fragment
      _ -> nil
    end
  end

  def fragment(_), do: nil

  def keys(body) when is_binary(body),
    do: Regex.scan(@reference, body) |> Enum.map(&Enum.at(&1, 1)) |> Enum.uniq()

  def keys(_), do: []

  # Expand source before Liquid, so salutations and unsubscribe links inside a
  # block use the same recipient context as the rest of the message.
  def expand(body, blocks) do
    missing = Enum.reject(keys(body), &is_binary(blocks[&1]))

    if missing == [] do
      {:ok, Regex.replace(@reference, body, fn _, key -> blocks[key] end)}
    else
      {:error, "Globaler Inhaltsblock fehlt: " <> Enum.join(missing, ", ")}
    end
  end

  def for_campaign(%Campaign{sent_at: sent_at, content_blocks_snapshot: snapshot})
      when not is_nil(sent_at),
      do: snapshot || %{}

  def for_campaign(%Campaign{project_id: nil}), do: %{}

  def for_campaign(campaign) do
    if referenced_keys(campaign) == [], do: %{}, else: content_map(campaign.project_id)
  end

  def referenced_keys(campaign) do
    template =
      case campaign.template do
        %{mjml_body: body} -> body
        _ -> nil
      end

    (keys(campaign.mjml_body) ++
       keys(template) ++
       Enum.flat_map(campaign.mjml_content || %{}, fn {_, value} -> keys(value) end))
    |> Enum.uniq()
  end

  # Called inside the delivery transaction, before recipient jobs are enqueued.
  def freeze(campaign) do
    campaign = Repo.preload(campaign, :template)
    keys = referenced_keys(campaign)

    if keys == [] do
      {:ok, %{}}
    else
      snapshot = Map.take(content_map(campaign.project_id), keys)
      frozen = %{campaign | content_blocks_snapshot: snapshot, sent_at: DateTime.utc_now()}

      case CampaignRenderer.render_preview(frozen) do
        %{valid?: true} -> {:ok, snapshot}
        %{errors: errors} -> {:error, {:invalid_content_blocks, errors}}
      end
    end
  end

  defp validate_render(%{valid?: false} = changeset), do: changeset

  defp validate_render(changeset) do
    block = apply_changes(changeset)
    output = Renderer.render_preview(%Renderer.Input{type: :mjml, mjml_body: block.mjml_body})

    if output.valid?,
      do: changeset,
      else: add_error(changeset, :mjml_body, Enum.join(output.errors, "; "))
  end
end
