defmodule Keila.Mailings.CampaignAttachmentDeliveryTest do
  use Keila.DataCase, async: false
  use Oban.Testing, repo: Keila.Repo
  import ExUnit.CaptureLog
  alias Keila.Mailings.{Attachments, DeliveryWorker}
  @moduletag :tmp_dir
  @pdf "%PDF-1.7\n%%EOF\n"

  setup %{tmp_dir: tmp_dir} do
    previous = Application.get_env(:keila, Attachments)
    Application.put_env(:keila, Attachments, dir: tmp_dir)
    on_exit(fn -> Application.put_env(:keila, Attachments, previous) end)
    path = Path.join(tmp_dir, "source.pdf")
    File.write!(path, @pdf)
    group = insert!(:group)
    project = insert!(:project, group_id: group.id)
    sender = insert!(:mailings_sender, project_id: project.id, config: %{type: "test"})
    campaign = insert!(:mailings_campaign, project_id: project.id, sender_id: sender.id)

    attachments =
      for name <- ["Programme.pdf", "Einladung.pdf"] do
        {:ok, attachment} = Attachments.add_attachment(campaign.id, path, name)
        attachment
      end

    %{
      campaign: campaign,
      project: project,
      sender: sender,
      attachments: attachments,
      dir: tmp_dir
    }
  end

  test "delivers every campaign attachment as a named PDF MIME attachment", ctx do
    message = message(ctx, campaign_id: ctx.campaign.id)
    assert :ok = perform_job(DeliveryWorker, %{"message_id" => message.id})
    assert_receive {:email, email}
    assert Enum.map(email.attachments, & &1.filename) == ["Programme.pdf", "Einladung.pdf"]

    assert Enum.all?(
             email.attachments,
             &(&1.content_type == "application/pdf" and &1.data == @pdf)
           )

    assert Enum.all?(email.attachments, &(&1.type == :attachment))
    assert Repo.reload(message).status == :sent
  end

  for kind <- [:transactional, :form] do
    test "does not add campaign attachments to #{kind} mail", ctx do
      params =
        case unquote(kind) do
          :transactional -> []
          :form -> [form_id: insert!(:contacts_form, project_id: ctx.project.id).id]
        end

      message = message(ctx, params)
      assert is_nil(message.campaign_id)
      assert :ok = perform_job(DeliveryWorker, %{"message_id" => message.id})
      assert_receive {:email, email}
      assert email.attachments == []
      assert email.subject == message.subject
      assert email.html_body == message.html_body
      assert email.text_body == message.text_body
    end
  end

  test "fails the message with a clear log instead of delivering with a missing file", ctx do
    attachment = List.last(ctx.attachments)
    File.rm!(Path.join(ctx.dir, attachment.storage_key))
    message = message(ctx, campaign_id: ctx.campaign.id)
    attachment_id = attachment.id

    log =
      capture_log(fn ->
        assert {:cancel, {:attachment_unavailable, ^attachment_id, :enoent}} =
                 perform_job(DeliveryWorker, %{"message_id" => message.id})
      end)

    assert log =~ "attachment_unavailable"
    assert log =~ attachment_id
    assert Repo.reload(message).status == :failed
    assert Repo.reload(message).failed_at
    refute_email_sent()
  end

  defp message(ctx, params) do
    insert!(
      :message,
      Keyword.merge(
        [
          project_id: ctx.project.id,
          sender_id: ctx.sender.id,
          status: :queued
        ],
        params
      )
    )
  end
end
