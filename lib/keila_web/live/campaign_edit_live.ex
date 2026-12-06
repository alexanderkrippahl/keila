defmodule KeilaWeb.CampaignEditLive do
  use KeilaWeb, :live_view
  require Keila
  require Logger

  alias Keila.Accounts
  alias Keila.Mailings
  alias Keila.Mailings.Attachments

  @impl true
  def mount(_params, session, socket) do
    Gettext.put_locale(session["locale"])

    project = session["current_project"]
    senders = session["senders"]
    segments = session["segments"]
    templates = session["templates"] || []
    campaign = session["campaign"]
    changeset = Ecto.Changeset.change(campaign, %{})
    account = session["account"]

    socket =
      socket
      |> assign(:current_project, project)
      |> assign(:campaign, campaign)
      |> assign(:senders, senders)
      |> assign(:segments, segments)
      |> assign(:templates, templates)
      |> assign(:changeset, changeset)
      |> assign(:settings_changeset, changeset)
      |> assign(:account, account)
      |> assign(:subscription_required, false)
      |> assign(:onboarding_required, false)
      |> assign(:send_preview_error, nil)
      |> assign(:attachment_error, nil)
      |> assign(:attachment_limits, Attachments.limits())
      |> put_attachments()
      |> allow_upload(:attachments,
        accept: ~w(.pdf),
        max_entries: Attachments.limits()[:max_count],
        max_file_size: Attachments.limits()[:max_file_size]
      )
      |> put_recipient_count()

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    Phoenix.View.render(KeilaWeb.CampaignView, "edit_live.html", assigns)
  end

  @impl true
  def handle_event("update", params, socket) do
    changeset = merged_changeset(socket, params["campaign"])

    socket =
      socket
      |> put_changesets(changeset)
      |> put_recipient_count()

    {:noreply, socket}
  end

  # One acknowledged update keeps the project document and the rendered MJML together.
  def handle_event("refresh-global-blocks", _params, socket) do
    blocks = Keila.Templates.ContentBlocks.editor_data(socket.assigns.current_project.id)
    {:reply, %{ok: true, blocks: blocks}, socket}
  end

  def handle_event("visual-editor-update", params, socket) do
    settings = Ecto.Changeset.get_field(socket.assigns.changeset, :settings)

    if settings.type == :mjml && settings.visual_editor do
      changeset = merged_changeset(socket, Map.take(params, ["json_body", "mjml_body"]))
      {:reply, %{ok: changeset.valid?}, put_changesets(socket, changeset)}
    else
      {:reply, %{ok: false}, socket}
    end
  end

  def handle_event("update-settings", params, socket) do
    changeset = merged_changeset(socket, params["campaign"])

    if changeset.valid? do
      socket =
        socket
        |> put_changesets(changeset)
        |> put_recipient_count()
        |> push_event("settings_validated", %{valid: true})

      {:noreply, socket}
    else
      socket =
        socket
        |> assign(:settings_changeset, %{changeset | action: :update})
        |> push_event("settings_validated", %{valid: false})

      {:noreply, socket}
    end
  end

  def handle_event("save", params, socket) do
    changeset = merged_changeset(socket, params["campaign"])
    merged_params = changeset.params || %{}

    Mailings.update_campaign(socket.assigns.campaign.id, merged_params, false)
    |> case do
      {:ok, campaign} ->
        {:noreply,
         redirect(socket, to: Routes.campaign_path(socket, :index, campaign.project_id))}

      {:error, changeset} ->
        {:noreply, put_changesets(socket, changeset)}
    end
  end

  def handle_event("send", _, socket) do
    params = socket.assigns.changeset.params || %{}

    Mailings.update_campaign(socket.assigns.campaign.id, params, true)
    |> case do
      {:ok, campaign} ->
        Mailings.deliver_campaign_async(campaign.id)

        {:noreply,
         redirect(socket,
           to: Routes.campaign_path(socket, :stats, campaign.project_id, campaign.id)
         )}

      {:error, changeset} ->
        {:noreply, put_changesets(socket, changeset)}
    end
  end

  def handle_event("schedule", params, socket) do
    scheduled_for =
      with schedule_params when is_map(schedule_params) <- params["schedule"],
           {:ok, date} <- Date.from_iso8601(schedule_params["date"]),
           {:ok, time} <- Time.from_iso8601(schedule_params["time"] <> ":00"),
           {:ok, datetime} <- DateTime.new(date, time, schedule_params["timezone"]),
           {:ok, scheduled_for} <- DateTime.shift_zone(datetime, "Etc/UTC") do
        scheduled_for
      else
        _ -> nil
      end

    params = socket.assigns.changeset.params || %{}

    with {:ok, campaign} <-
           Mailings.update_campaign(socket.assigns.campaign.id, params, true),
         {:ok, campaign} <-
           Mailings.schedule_campaign(campaign.id, %{scheduled_for: scheduled_for}) do
      {:noreply, redirect(socket, to: Routes.campaign_path(socket, :index, campaign.project_id))}
    else
      {:error, changeset} ->
        {:noreply, put_changesets(socket, changeset)}
    end
  end

  def handle_event("unschedule", _params, socket) do
    handle_event("schedule", %{}, socket)
  end

  # TODO: This should be re-implemented at the context module level once
  # the campaign refactor is complete (see https://github.com/pentacent/keila/issues/355)
  def handle_event("send-preview", %{"emails" => raw_emails}, socket) do
    with {:ok, contacts} <- get_preview_contacts(socket, raw_emails),
         {:ok, campaign} <- get_preview_campaign(socket),
         {:ok, sender} <- get_preview_sender(socket, campaign.sender_id),
         :ok <- ensure_preview_recipients_allowed(contacts),
         :ok <- ensure_account_has_subscription(socket.assigns.account),
         :ok <- ensure_account_active(socket.assigns.account),
         :ok <- maybe_consume_preview_credits(socket.assigns.account, contacts),
         :ok <- send_previews(socket, contacts, campaign, sender) do
      {:noreply, socket |> push_event("preview-sent", %{})}
    else
      {:error, :subscription_required} -> {:noreply, assign(socket, :subscription_required, true)}
      {:error, :onboarding_required} -> {:noreply, assign(socket, :onboarding_required, true)}
      {:error, message} -> {:noreply, assign(socket, :send_preview_error, message)}
    end
  end

  def handle_event("dismiss-preview-error", _, socket) do
    {:noreply,
     socket
     |> assign(:send_preview_error, nil)
     |> assign(:subscription_required, false)
     |> assign(:onboarding_required, false)}
  end

  def handle_event("validate-attachments", _params, socket) do
    {:noreply, socket |> assign(:attachment_error, nil) |> put_attachments()}
  end

  def handle_event("cancel-attachment-upload", %{"ref" => ref}, socket) do
    {:noreply, cancel_upload(socket, :attachments, ref)}
  end

  def handle_event("upload-attachments", _params, socket) do
    socket = put_attachments(socket)
    {_complete, in_progress} = uploaded_entries(socket, :attachments)

    cond do
      not socket.assigns.attachments_editable? ->
        {:noreply, put_attachment_error(socket, :campaign_locked)}

      in_progress != [] ->
        {:noreply, put_attachment_error(socket, :upload_in_progress)}

      true ->
        results =
          consume_uploaded_entries(socket, :attachments, fn %{path: path}, entry ->
            result =
              Attachments.add_attachment(socket.assigns.campaign.id, path, entry.client_name)

            {:ok, result}
          end)

        error =
          Enum.find_value(results, fn
            {:error, reason} -> reason
            {:ok, _attachment} -> nil
          end)

        {:noreply, socket |> put_attachment_error(error) |> put_attachments()}
    end
  end

  def handle_event("remove-attachment", %{"id" => id}, socket) do
    result =
      if Enum.any?(socket.assigns.campaign_attachments, &(&1.id == id)) do
        Attachments.remove_attachment(socket.assigns.campaign.id, id)
      else
        {:error, :not_found}
      end

    error =
      case result do
        :ok -> nil
        {:error, reason} -> reason
      end

    {:noreply, socket |> put_attachment_error(error) |> put_attachments()}
  end

  # Content changed by the email editor component (e.g. merged template slots).
  @impl true
  def handle_info({:email_editor, params}, socket) do
    changeset = merged_changeset(socket, params)
    {:noreply, put_changesets(socket, changeset)}
  end

  # Preview delivery runs in tasks; consume their completion without remounting the editor.
  def handle_info({ref, _result}, socket) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, socket}
  end

  defp get_preview_contacts(socket, raw_emails) do
    project = socket.assigns.current_project

    contacts =
      raw_emails
      |> String.split(",")
      |> Enum.map(&String.trim(&1))
      |> Enum.filter(&Keila.EmailAddress.valid?/1)
      |> Enum.map(fn email ->
        case Keila.Contacts.get_project_contact_by_email(project.id, email) do
          nil -> %Keila.Contacts.Contact{id: "c_id", email: email}
          contact -> contact
        end
      end)

    case length(contacts) do
      0 -> {:error, gettext("No valid email addresses entered.")}
      n when n > 5 -> {:error, gettext("Please enter no more than five addresses.")}
      _ -> {:ok, contacts}
    end
  end

  defp put_attachments(socket) do
    campaign = Mailings.get_campaign(socket.assigns.campaign.id)

    socket
    |> assign(:campaign_attachments, Attachments.list_attachments(socket.assigns.campaign.id))
    |> assign(:attachments_editable?, Attachments.editable?(campaign))
  end

  defp put_attachment_error(socket, nil), do: assign(socket, :attachment_error, nil)

  defp put_attachment_error(socket, reason) do
    assign(socket, :attachment_error, KeilaWeb.CampaignView.attachment_error_message(reason))
  end

  defp get_preview_campaign(socket) do
    case Ecto.Changeset.apply_action(socket.assigns.changeset, :update) do
      {:ok, campaign} -> {:ok, campaign}
      {:error, _} -> {:error, gettext("Invalid campaign settings.")}
    end
  end

  defp get_preview_sender(socket, sender_id) do
    case Enum.find(socket.assigns.senders, &(&1.id == sender_id)) do
      nil -> {:error, gettext("You must select a sender first.")}
      sender -> {:ok, sender}
    end
  end

  Keila.if_cloud do
    defp ensure_account_has_subscription(account) do
      if Keila.Accounts.has_credits?(account.id, 1) do
        :ok
      else
        {:error, :subscription_required}
      end
    end
  else
    defp ensure_account_has_subscription(_account), do: :ok
  end

  Keila.if_cloud do
    defp ensure_account_active(%{status: :active}), do: :ok
    defp ensure_account_active(_), do: {:error, :onboarding_required}
  else
    defp ensure_account_active(_project_id), do: :ok
  end

  Keila.if_cloud do
    defp maybe_consume_preview_credits(account, contacts) do
      recipients_count = length(contacts)

      case Accounts.consume_credits(account.id, recipients_count) do
        :ok ->
          :ok

        _other ->
          if is_nil(KeilaCloud.Billing.get_account_subscription(account.id)) do
            {:error, :subscription_required}
          else
            {:error, gettext("Insufficient credits.")}
          end
      end
    end
  else
    defp maybe_consume_preview_credits(account, contacts) do
      recipients_count = length(contacts)

      case Accounts.consume_credits(account.id, recipients_count) do
        :ok ->
          :ok

        _other ->
          {:error, gettext("Insufficient credits.")}
      end
    end
  end

  defp send_previews(socket, contacts, %Mailings.Campaign{} = campaign, sender) do
    # Read every attachment before starting any preview delivery.
    case Mailings.Attachments.put_attachments(Swoosh.Email.new(), campaign.id) do
      {:ok, email} ->
        deliver_previews(socket, contacts, campaign, sender, email)
        :ok

      {:error, reason} ->
        Logger.error("Campaign preview #{campaign.id}: #{inspect(reason)}")
        {:error, gettext("An attachment is unavailable. No preview emails were sent.")}
    end
  end

  defp ensure_preview_recipients_allowed(contacts) do
    emails = Enum.map(contacts, &Swoosh.Email.to(Swoosh.Email.new(), &1.email))

    case Keila.Contacts.CommunicationSuppression.ensure_allowed(emails) do
      :ok ->
        :ok

      {:error, :communication_blocked} ->
        {:error,
         gettext("A recipient is blocked from communication. No preview emails were sent.")}
    end
  end

  defp deliver_previews(socket, contacts, %Mailings.Campaign{} = campaign, sender, email) do
    template = current_template(socket, campaign)
    subject = gettext("[Preview] %{subject}", subject: campaign.subject)

    for contact <- contacts do
      Task.async(fn ->
        campaign = %Mailings.Campaign{
          campaign
          | subject: subject,
            sender: sender,
            template: template
        }

        # TODO: Once campaign sending has been refactored, enqueue these messages to ensure
        # rate limits are respected
        output = Mailings.CampaignRenderer.render_preview(campaign, contact)

        if output.valid? do
          email
          |> Swoosh.Email.to(contact.email)
          |> Swoosh.Email.subject(output.subject)
          |> Swoosh.Email.html_body(output.html_body)
          |> Swoosh.Email.text_body(output.text_body)
          |> Keila.Mailer.deliver_with_sender(sender)
        end
      end)
    end
  end

  defp merged_changeset(socket, params) do
    params = maybe_parse_json_body(params)

    merged_params =
      Mailings.Campaign.preview_changeset(socket.assigns.changeset, params)
      |> Map.fetch!(:params)
      |> then(fn params -> params || %{} end)

    Mailings.Campaign.preview_changeset(socket.assigns.campaign, merged_params)
  end

  defp maybe_parse_json_body(%{"json_body" => raw_json_body} = params)
       when is_binary(raw_json_body) do
    case Jason.decode(raw_json_body) do
      {:ok, json_body} -> Map.replace!(params, "json_body", json_body)
      _other -> params
    end
  end

  defp maybe_parse_json_body(params), do: params

  defp put_recipient_count(socket) do
    segment_id = Ecto.Changeset.get_field(socket.assigns.changeset, :segment_id)

    if !Map.has_key?(socket.assigns, :segment_id) ||
         Map.get(socket.assigns, :segment_id) != segment_id do
      segment_filter =
        case segment_id do
          nil ->
            %{}

          segment_id ->
            segments = socket.assigns.segments

            Enum.find_value(segments, fn segment ->
              if segment.id == segment_id, do: segment.filter
            end)
        end

      filter = %{"$and" => [segment_filter, %{"status" => "active"}]}

      recipient_count =
        Keila.Contacts.get_project_contacts_count(socket.assigns.current_project.id,
          filter: filter
        )

      segment_name =
        Enum.find_value(socket.assigns.segments, &if(&1.id == segment_id, do: &1.name))

      socket
      |> assign(:segment_id, segment_id)
      |> assign(:segment_name, segment_name)
      |> assign(:recipient_count, recipient_count)
    else
      socket
    end
  end

  def put_changesets(socket, changeset) do
    socket
    |> assign(:changeset, changeset)
    |> assign(:settings_changeset, changeset)
  end

  defp current_template(socket, campaign) do
    Enum.find(socket.assigns.templates, &(&1.id == campaign.template_id))
  end
end
