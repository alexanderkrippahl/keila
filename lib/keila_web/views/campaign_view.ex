defmodule KeilaWeb.CampaignView do
  use KeilaWeb, :view
  require Keila
  import Ecto.Changeset, only: [get_field: 2]

  def recipient_group_name(%{kind: :manual, name: name}), do: gettext("List: %{name}", name: name)
  def recipient_group_name(segment), do: segment.name

  def attachment_size(bytes) when bytes >= 1_000_000,
    do: "#{Float.round(bytes / 1_000_000, 2)} MB"

  def attachment_size(bytes) when bytes >= 1_000,
    do: "#{Float.round(bytes / 1_000, 2)} KB"

  def attachment_size(bytes), do: "#{bytes} B"

  def attachment_error_message(reason) when reason in [:not_accepted, :invalid_type],
    do: gettext("Only PDF files with valid PDF content are allowed.")

  def attachment_error_message(reason) when reason in [:too_large, :file_too_large],
    do:
      gettext("Each attachment must be no larger than %{size}.",
        size: attachment_size(Keila.Mailings.Attachments.limits()[:max_file_size])
      )

  def attachment_error_message(:too_many_files),
    do:
      gettext("A campaign can have at most %{count} attachments.",
        count: Keila.Mailings.Attachments.limits()[:max_count]
      )

  def attachment_error_message(:total_too_large),
    do:
      gettext("Attachments must not exceed %{size} in total.",
        size: attachment_size(Keila.Mailings.Attachments.limits()[:max_total_size])
      )

  def attachment_error_message(:campaign_locked),
    do: gettext("Attachments cannot be changed after scheduling or sending.")

  def attachment_error_message(:invalid_filename),
    do: gettext("This filename is invalid or too long.")

  def attachment_error_message(:not_found), do: gettext("This attachment no longer exists.")

  def attachment_error_message(:upload_in_progress),
    do: gettext("Please wait for the uploads to finish.")

  def attachment_error_message(_reason),
    do: gettext("Could not update attachments. Please try again or contact your administrator.")

  def plain_text_preview(text) do
    """
    <!doctype html>
    <html>
      <head><meta charset="utf-8"/></head>
      <body style="margin: 0; padding: 20px; background: #eee; font-family: mono;;">
        <div style="max-width: 80ch; margin: 0 auto; padding: 20px;background: white; white-space: pre-line">
    #{text}
        </div>
      </body>
    </html>
    """
  end
end
