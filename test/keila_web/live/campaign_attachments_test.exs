defmodule KeilaWeb.CampaignAttachmentsTest do
  use KeilaWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import ExUnit.CaptureLog
  alias Keila.Mailings.Attachments
  @moduletag :tmp_dir
  @pdf "%PDF-1.7\n%%EOF\n"

  setup %{conn: conn, tmp_dir: tmp_dir} do
    Application.put_env(:swoosh, :shared_test_process, self())
    on_exit(fn -> Application.delete_env(:swoosh, :shared_test_process) end)
    previous = Application.get_env(:keila, Attachments)
    dir = Path.join(tmp_dir, "private")
    Application.put_env(:keila, Attachments, dir: dir)
    on_exit(fn -> Application.put_env(:keila, Attachments, previous) end)
    path = Path.join(tmp_dir, "source.pdf")
    File.write!(path, @pdf)
    {conn, project} = with_login_and_project(conn, cloud_activate: true)
    sender = insert!(:mailings_sender, project_id: project.id, config: %{type: "test"})

    campaign =
      insert!(:mailings_campaign,
        project_id: project.id,
        sender_id: sender.id,
        text_body: "Hello there!",
        settings: %{type: :text}
      )

    %{conn: conn, project: project, campaign: campaign, path: path, dir: dir}
  end

  test "preview delivery includes every attachment", ctx do
    for name <- ["Programme.pdf", "Einladung.pdf"] do
      assert {:ok, _} = Attachments.add_attachment(ctx.campaign.id, ctx.path, name)
    end

    {:ok, view, _html} = editor(ctx)
    view |> form("[phx-submit=send-preview]", emails: "reader@example.org") |> render_submit()
    assert_push_event(view, "preview-sent", %{})
    assert_receive {:email, email}, 2_000
    assert email.to == [{"", "reader@example.org"}]
    assert Enum.map(email.attachments, & &1.filename) == ["Programme.pdf", "Einladung.pdf"]

    assert Enum.all?(
             email.attachments,
             &(&1.data == @pdf and &1.content_type == "application/pdf")
           )

    assert render(view) =~ "Edit Campaign"
  end

  test "missing attachment prevents all preview delivery and shows an error", ctx do
    {:ok, attachment} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "Programme.pdf")
    File.rm!(Path.join(ctx.dir, attachment.storage_key))
    {:ok, view, _html} = editor(ctx)

    log =
      capture_log(fn ->
        assert view
               |> form("[phx-submit=send-preview]", emails: "one@example.org,two@example.org")
               |> render_submit() =~ "An attachment is unavailable. No preview emails were sent."
      end)

    assert log =~ "attachment_unavailable"
    refute_email_sent()
  end

  defp editor(ctx) do
    ctx.conn
    |> get(Routes.campaign_path(ctx.conn, :edit, ctx.project.id, ctx.campaign.id))
    |> live()
  end
end
