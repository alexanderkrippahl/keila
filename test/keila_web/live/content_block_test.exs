defmodule KeilaWeb.ContentBlockTest do
  use KeilaWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias Keila.Templates.ContentBlocks

  setup %{conn: conn} do
    {conn, project} = with_login_and_project(conn)
    {:ok, block} = ContentBlocks.create(project.id, %{"name" => "Footer", "key" => "footer"})
    %{conn: conn, project: project, block: block}
  end

  test "central block can be edited visually and saved", ctx do
    {:ok, view, html} =
      ctx.conn
      |> get(Routes.content_block_path(ctx.conn, :edit, ctx.project.id, ctx.block.id))
      |> live()

    assert html =~ "phx-hook=\"VisualEditor\""
    assert html =~ "data-global-blocks-enabled=\"false\""

    body =
      String.replace(
        ctx.block.mjml_body,
        "Hier steht dein wiederverwendbarer Inhalt.",
        "Neue Fußzeile"
      )

    render_hook(view, "visual-editor-update", %{"mjml_body" => body, "json_body" => "{}"})

    view
    |> form("#content-block")
    |> render_submit(%{
      "block" => %{"name" => "Logen-Fußzeile", "mjml_body" => body, "json_body" => "{}"}
    })

    assert render(view) =~ "Inhaltsblock gespeichert"
    assert ContentBlocks.get(ctx.project.id, ctx.block.id).mjml_body =~ "Neue Fußzeile"
  end

  test "editor refresh exposes only blocks in the authenticated project", ctx do
    other = insert!(:project, group_id: ctx.project.group_id)

    {:ok, foreign} =
      ContentBlocks.create(other.id, %{"name" => "Foreign secret", "key" => "secret"})

    campaign =
      insert!(:mailings_campaign,
        project_id: ctx.project.id,
        settings: %{type: :mjml, visual_editor: true}
      )

    {:ok, view, html} =
      ctx.conn
      |> get(Routes.campaign_path(ctx.conn, :edit, ctx.project.id, campaign.id))
      |> live()

    assert html =~ "Footer"
    refute html =~ "Foreign secret"
    render_hook(view, "refresh-global-blocks", %{"project_id" => other.id})
    refute render(view) =~ "Foreign secret"

    assert_error_sent 404, fn ->
      get(ctx.conn, Routes.content_block_path(ctx.conn, :edit, ctx.project.id, foreign.id))
    end
  end
end
