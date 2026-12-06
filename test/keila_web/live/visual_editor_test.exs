defmodule KeilaWeb.VisualEditorTest do
  use KeilaWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias Keila.Mailings

  @mjml ~s(<mjml><mj-body><mj-section><mj-column><mj-text>Gästeabend<br />Das Gute</mj-text><mj-text>{{ contact.data.anrede_normal | default: "Guten Tag," }}</mj-text><mj-text><a href="{{ unsubscribe_link }}">Abmelden</a></mj-text></mj-column></mj-section></mj-body></mjml>)
  @project %{
    "format" => "keila-visual-v1",
    "project" => %{"pages" => [%{"component" => "example"}]}
  }

  setup %{conn: conn} do
    {conn, project} = with_login_and_project(conn)

    campaign =
      insert!(:mailings_campaign,
        project_id: project.id,
        settings: %{type: :mjml, visual_editor: true},
        mjml_body: @mjml
      )

    %{conn: conn, project: project, campaign: campaign}
  end

  test "visual editor saves both representations, reopens and clones", ctx do
    {:ok, view, html} = editor(ctx)
    assert html =~ "phx-hook=\"VisualEditor\""
    refute html =~ "phx-hook=\"MjmlEditor\""

    params = %{
      "json_body" => Jason.encode!(@project),
      "mjml_body" => String.replace(@mjml, "Das Gute", "Neuer Titel")
    }

    render_hook(view, "visual-editor-update", params)
    view |> form("#campaign") |> render_submit(%{"campaign" => params})
    campaign = Mailings.get_campaign(ctx.campaign.id)
    assert campaign.json_body == @project
    assert campaign.mjml_body =~ "Neuer Titel"
    {:ok, reopened, _} = editor(%{ctx | campaign: campaign})
    assert has_element?(reopened, "[data-visual-project]", "keila-visual-v1")
    assert {:ok, clone} = Mailings.clone_campaign(campaign.id, %{"subject" => "Copy"})
    assert clone.settings.visual_editor
    assert clone.json_body == @project
    assert clone.mjml_body == campaign.mjml_body
    refute clone.sent_at
  end

  test "acknowledged edits use the actual Liquid and MJML server preview", ctx do
    {:ok, view, _} = editor(ctx)

    html =
      render_hook(view, "visual-editor-update", %{
        "json_body" => Jason.encode!(@project),
        "mjml_body" => @mjml
      })

    assert html =~ "Guten Tag,"
    refute html =~ "Parsing error"
    assert has_element?(view, "#campaign-email-preview-data", "Das Gute")
  end

  test "existing MJML campaigns retain their code editor", ctx do
    {:ok, campaign} =
      Mailings.update_campaign(
        ctx.campaign.id,
        %{"settings" => %{"id" => ctx.campaign.settings.id, "visual_editor" => false}},
        false
      )

    {:ok, view, html} = editor(%{ctx | campaign: campaign})
    assert html =~ "phx-hook=\"MjmlEditor\""
    refute html =~ "phx-hook=\"VisualEditor\""
    render_hook(view, "visual-editor-update", %{"mjml_body" => "unexpected", "json_body" => "{}"})
    refute render(view) =~ "unexpected"
  end

  test "new visual campaigns have explicit editor settings", ctx do
    conn =
      post(ctx.conn, Routes.campaign_path(ctx.conn, :post_new, ctx.project.id),
        campaign: %{subject: "New visual", settings: %{type: "visual"}}
      )

    assert redirected_to(conn) =~ "/campaigns/"
    campaign = Mailings.get_latest_project_campaign(ctx.project.id)
    assert campaign.settings.type == :mjml
    assert campaign.settings.visual_editor
    assert campaign.mjml_body =~ "<mjml>"
  end

  test "actual browser export renders with the production Liquid and MRML pipeline", ctx do
    fixture =
      File.read!(Path.expand("../../fixtures/visual-editor-project.json", __DIR__))
      |> Jason.decode!()

    {:ok, campaign} = Mailings.update_campaign(ctx.campaign.id, fixture, false)

    contact = %Keila.Contacts.Contact{
      email: "example@example.org",
      data: %{"anrede_normal" => "Sehr geehrter Herr Beispiel,"}
    }

    output =
      Mailings.CampaignRenderer.render_preview(%{campaign | template: nil, sender: nil}, contact)

    assert output.valid?, inspect(output.errors)
    assert output.html_body =~ "Sehr geehrter Herr Beispiel,"
    assert output.html_body =~ "Gästeabend!"
    assert output.html_body =~ "Das Gute"
    assert output.html_body =~ "Linke Spalte"
    assert output.html_body =~ "font-size:13px"
    assert output.html_body =~ "Von diesen E-Mails abmelden"
    assert campaign.json_body["format"] == "keila-visual-v1"
  end

  defp editor(ctx) do
    ctx.conn
    |> get(Routes.campaign_path(ctx.conn, :edit, ctx.project.id, ctx.campaign.id))
    |> live()
  end

  test "edited button destination survives saving and production rendering", ctx do
    fixture =
      File.read!(Path.expand("../../fixtures/visual-editor-buttons.json", __DIR__))
      |> Jason.decode!()

    {:ok, view, _} = editor(ctx)
    render_hook(view, "visual-editor-update", fixture)
    view |> form("#campaign") |> render_submit(%{"campaign" => fixture})
    campaign = Mailings.get_campaign(ctx.campaign.id)
    assert campaign.json_body["format"] == "keila-visual-v1"

    output = Mailings.CampaignRenderer.render_preview(%{campaign | template: nil, sender: nil})
    assert output.valid?, inspect(output.errors)

    button =
      output.html_body
      |> Floki.parse_document!()
      |> Floki.find("a")
      |> Enum.find(&(Floki.text(&1) == "Anmeldung & Rückfragen"))

    assert button

    assert Floki.attribute(button, "href") ==
             ["https://lichtamstein.de/gaesteabend?termin=1&quelle=newsletter"]
  end
end
