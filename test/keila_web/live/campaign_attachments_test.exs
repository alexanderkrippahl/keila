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

  test "uploads two PDFs and removes one from the editor", ctx do
    {:ok, view, html} = editor(ctx)
    assert html =~ "Attachments"

    upload_files(view, ["Programme.pdf", "Einladung.pdf"])
    view |> form("#attachment-upload-form") |> render_submit()
    attachments = Attachments.list_attachments(ctx.campaign.id)
    assert length(attachments) == 2
    first = Enum.find(attachments, &(&1.filename == "Programme.pdf"))
    second = Enum.find(attachments, &(&1.filename == "Einladung.pdf"))
    assert has_element?(view, "#attachment-#{first.id}", "Programme.pdf")
    assert has_element?(view, "#attachment-#{second.id}", "Einladung.pdf")
    view |> element("#attachment-#{first.id} button") |> render_click()
    assert Attachments.list_attachments(ctx.campaign.id) == [second]
    refute File.exists?(Path.join(ctx.dir, first.storage_key))
  end

  test "rejects a disguised non-PDF upload with an understandable error", ctx do
    {:ok, view, _} = editor(ctx)

    upload =
      file_input(view, "#attachment-upload-form", :attachments, [
        %{name: "fake.pdf", content: "Not a PDF", type: "application/pdf"}
      ])

    render_upload(upload, "fake.pdf")

    assert view |> form("#attachment-upload-form") |> render_submit() =~
             "Only PDF files with valid PDF content are allowed."

    assert Attachments.list_attachments(ctx.campaign.id) == []
  end

  test "enforces the campaign count across multiple uploads", ctx do
    for i <- 1..4, do: Attachments.add_attachment(ctx.campaign.id, ctx.path, "#{i}.pdf")
    {:ok, view, _} = editor(ctx)

    upload_files(view, ["five.pdf", "six.pdf"])

    assert view |> form("#attachment-upload-form") |> render_submit() =~
             "A campaign can have at most 5 attachments."

    assert length(Attachments.list_attachments(ctx.campaign.id)) == 5
  end

  test "a stale editor cannot remove files after the campaign is scheduled", ctx do
    {:ok, attachment} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "Programme.pdf")
    {:ok, view, _} = editor(ctx)

    ctx.campaign
    |> Ecto.Changeset.change(scheduled_for: DateTime.utc_now(:second))
    |> Keila.Repo.update!()

    assert view |> element("#attachment-#{attachment.id} button") |> render_click() =~
             "Attachments cannot be changed after scheduling or sending."

    refute has_element?(view, "#attachment-upload-form")
    assert Attachments.list_attachments(ctx.campaign.id) == [attachment]
  end

  test "a stale editor cannot upload files after the campaign is sent", ctx do
    {:ok, view, _} = editor(ctx)

    upload =
      file_input(view, "#attachment-upload-form", :attachments, [
        %{name: "Programme.pdf", content: @pdf, type: "application/pdf"}
      ])

    render_upload(upload, "Programme.pdf")

    ctx.campaign
    |> Ecto.Changeset.change(sent_at: DateTime.utc_now(:second))
    |> Keila.Repo.update!()

    assert view |> form("#attachment-upload-form") |> render_submit() =~
             "Attachments cannot be changed after scheduling or sending."

    assert Attachments.list_attachments(ctx.campaign.id) == []
  end

  test "sent campaign statistics show a read-only list", ctx do
    {:ok, _} = Attachments.add_attachment(ctx.campaign.id, ctx.path, "Programme.pdf")

    ctx.campaign
    |> Ecto.Changeset.change(sent_at: DateTime.utc_now(:second))
    |> Keila.Repo.update!()

    {:ok, view, _} =
      ctx.conn
      |> get(Routes.campaign_path(ctx.conn, :stats, ctx.project.id, ctx.campaign.id))
      |> live()

    assert has_element?(view, "#campaign-attachments", "Programme.pdf")
    refute has_element?(view, "#attachment-upload-form")
    refute has_element?(view, "[phx-click=remove-attachment]")
  end

  test "a forged remove event cannot delete another campaign's attachment", ctx do
    other_project = insert!(:project, group_id: ctx.project.group_id)
    other = insert!(:mailings_campaign, project_id: other_project.id)
    {:ok, attachment} = Attachments.add_attachment(other.id, ctx.path, "Private.pdf")
    {:ok, view, _} = editor(ctx)

    assert render_click(view, "remove-attachment", %{"id" => attachment.id}) =~
             "This attachment no longer exists."

    assert Attachments.list_attachments(other.id) == [attachment]
    assert File.exists?(Path.join(ctx.dir, attachment.storage_key))
  end

  defp upload_files(view, filenames) do
    # A consumed entry closes its test transport, so use one test client per file.
    for filename <- filenames do
      view
      |> file_input("#attachment-upload-form", :attachments, [
        %{name: filename, content: @pdf, type: "application/pdf"}
      ])
      |> render_upload(filename)
    end
  end

  test "LiveView rejects unsupported extensions and displays its validation error", ctx do
    {:ok, view, _} = editor(ctx)

    upload =
      file_input(view, "#attachment-upload-form", :attachments, [
        %{name: "programme.txt", content: @pdf, type: "text/plain"}
      ])

    assert {:error, _} = render_upload(upload, "programme.txt")
    assert render(view) =~ "Only PDF files with valid PDF content are allowed."
    assert Attachments.list_attachments(ctx.campaign.id) == []
  end

  test "LiveView rejects oversized files before accepting their contents", ctx do
    {:ok, view, _} = editor(ctx)

    upload =
      file_input(view, "#attachment-upload-form", :attachments, [
        %{
          name: "programme.pdf",
          content: "%PDF-" <> :binary.copy("x", 4_999_996),
          type: "application/pdf"
        }
      ])

    assert {:error, _} = render_upload(upload, "programme.pdf")
    assert render(view) =~ "Each attachment must be no larger than 5.0 MB."
    assert Attachments.list_attachments(ctx.campaign.id) == []
  end

  test "the public archive contains no attachment metadata or download links", ctx do
    {:ok, attachment} =
      Attachments.add_attachment(ctx.campaign.id, ctx.path, "Private-programme.pdf")

    Keila.Mailings.enable_public_link!(ctx.campaign.id)

    ctx.campaign
    |> Ecto.Changeset.change(sent_at: DateTime.utc_now(:second))
    |> Keila.Repo.update!()

    conn = get(build_conn(), Routes.public_campaign_path(ctx.conn, :show, ctx.campaign.id))
    assert conn.status == 200
    assert conn.resp_body =~ "Hello there!"
    refute conn.resp_body =~ attachment.filename
    refute conn.resp_body =~ attachment.storage_key
    assert get(build_conn(), "/attachments/#{attachment.storage_key}").status == 404
  end

  test "the attachment section and validation messages are translated into German", ctx do
    ctx.conn.assigns.current_user
    |> Ecto.Changeset.change(locale: "de")
    |> Keila.Repo.update!()

    {:ok, view, _} = editor(ctx)
    assert has_element?(view, "#attachments-heading", "Anhänge")
    assert has_element?(view, "#attachment-upload-form button", "Anhänge hochladen")

    upload =
      file_input(view, "#attachment-upload-form", :attachments, [
        %{name: "fake.pdf", content: "Not a PDF", type: "application/pdf"}
      ])

    render_upload(upload, "fake.pdf")

    assert view |> form("#attachment-upload-form") |> render_submit() =~
             "Es sind nur PDF-Dateien mit gültigem PDF-Inhalt erlaubt."
  end
end
