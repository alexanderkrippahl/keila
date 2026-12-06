defmodule Keila.Templates.ContentBlocksTest do
  use Keila.DataCase, async: true
  use Oban.Testing, repo: Keila.Repo
  alias Keila.Templates.ContentBlocks
  alias Keila.Mailings
  alias Keila.Mailings.CampaignRenderer

  setup do
    insert!(:group)
    user = insert!(:user)
    {:ok, project} = Keila.Projects.create_project(user.id, params(:project))
    {:ok, other} = Keila.Projects.create_project(user.id, params(:project))

    {:ok, block} =
      ContentBlocks.create(project.id, %{
        "name" => "Footer",
        "key" => "footer",
        "mjml_body" => body("Stand eins")
      })

    campaign =
      insert!(:mailings_campaign,
        project_id: project.id,
        mjml_body: "<mjml><mj-body>{{ blocks.footer }}</mj-body></mjml>",
        settings: %{type: :mjml, visual_editor: true}
      )

    %{project: project, other: other, block: block, campaign: campaign}
  end

  test "project scope, unique keys, immutable key and no nested references", ctx do
    assert ContentBlocks.get(ctx.other.id, ctx.block.id) == nil
    assert ContentBlocks.content_map(ctx.other.id) == %{}

    assert {:error, _} =
             ContentBlocks.create(ctx.project.id, %{"name" => "Duplicate", "key" => "footer"})

    assert {:ok, updated} =
             ContentBlocks.update(ctx.project.id, ctx.block, %{
               "key" => "other",
               "name" => "Neuer Name"
             })

    assert updated.key == "footer"

    assert {:error, _} =
             ContentBlocks.update(ctx.project.id, updated, %{
               "mjml_body" => body("{{ blocks.footer }}")
             })
  end

  test "drafts and scheduled campaigns use central updates without stale Liquid cache", ctx do
    assert preview(ctx.campaign) =~ "Stand eins"

    assert {:ok, _} =
             ContentBlocks.update(ctx.project.id, ctx.block, %{"mjml_body" => body("Stand zwei")})

    assert preview(ctx.campaign) =~ "Stand zwei"
    assert preview(%{ctx.campaign | scheduled_for: DateTime.utc_now()}) =~ "Stand zwei"
  end

  test "recipient Liquid inside blocks is resolved and missing blocks fail closed", ctx do
    {:ok, _} =
      ContentBlocks.update(ctx.project.id, ctx.block, %{
        "mjml_body" =>
          body("Hallo {{ contact.first_name }} <a href=\"{{ unsubscribe_link }}\">Abmelden</a>")
      })

    output =
      CampaignRenderer.render_preview(ctx.campaign, %Keila.Contacts.Contact{first_name: "Alice"})

    assert output.valid?
    assert output.html_body =~ "Hallo Alice"
    assert output.html_body =~ "#unsubscribe-preview-link"
    missing = %{ctx.campaign | project_id: ctx.other.id}
    refute CampaignRenderer.render_preview(missing).valid?
  end

  test "delivery freezes blocks before jobs; clones resolve the latest central version", ctx do
    insert!(:contact, project_id: ctx.project.id)

    sender =
      insert!(:mailings_sender,
        project_id: ctx.project.id,
        config: %Mailings.Sender.Config{type: "test"}
      )

    {:ok, campaign} =
      Mailings.update_campaign(ctx.campaign.id, %{"sender_id" => sender.id}, false)

    assert :ok = Mailings.deliver_campaign(campaign.id)
    sent = Mailings.get_campaign(campaign.id)
    assert sent.sent_at
    assert sent.content_blocks_snapshot["footer"] =~ "Stand eins"

    {:ok, _} =
      ContentBlocks.update(ctx.project.id, ctx.block, %{"mjml_body" => body("Stand zwei")})

    assert preview(sent) =~ "Stand eins"
    refute preview(sent) =~ "Stand zwei"
    {:ok, clone} = Mailings.clone_campaign(sent.id)
    assert is_nil(clone.content_blocks_snapshot)
    assert preview(clone) =~ "Stand zwei"
  end

  test "missing references prevent delivery and do not mark campaign sent", ctx do
    insert!(:contact, project_id: ctx.other.id)
    sender = insert!(:mailings_sender, project_id: ctx.other.id)

    campaign =
      insert!(:mailings_campaign,
        project_id: ctx.other.id,
        sender_id: sender.id,
        settings: %{type: :mjml},
        mjml_body: ctx.campaign.mjml_body
      )

    assert {:error, {:invalid_content_blocks, _}} = Mailings.deliver_campaign(campaign.id)
    refute Mailings.get_campaign(campaign.id).sent_at
    refute Repo.exists?(from m in Mailings.Message, where: m.campaign_id == ^campaign.id)
  end

  test "concurrent central edits cannot overwrite a newer version", ctx do
    assert {:ok, _} = ContentBlocks.update(ctx.project.id, ctx.block, %{"name" => "Newer"})
    assert {:error, _} = ContentBlocks.update(ctx.project.id, ctx.block, %{"name" => "Stale"})
  end

  defp body(text),
    do:
      "<mjml><mj-body><mj-section><mj-column><mj-text>#{text}</mj-text></mj-column></mj-section></mj-body></mjml>"

  defp preview(campaign) do
    output = CampaignRenderer.render_preview(campaign)
    assert output.valid?, inspect(output.errors)
    output.html_body
  end
end
