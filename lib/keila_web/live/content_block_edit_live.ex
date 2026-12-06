defmodule KeilaWeb.ContentBlockEditLive do
  use KeilaWeb, :live_view
  alias Keila.Templates.{ContentBlock, ContentBlocks}

  @impl true
  def mount(_params, session, socket) do
    Gettext.put_locale(session["locale"])
    block = session["block"]

    {:ok,
     assign(socket,
       current_project: session["current_project"],
       block: block,
       changeset: Ecto.Changeset.change(block),
       saved: false
     )}
  end

  @impl true
  def render(assigns),
    do: Phoenix.View.render(KeilaWeb.ContentBlockView, "edit_live.html", assigns)

  @impl true
  def handle_event("update", %{"block" => params}, socket) do
    {:noreply, merge(socket, params)}
  end

  def handle_event("visual-editor-update", params, socket) do
    socket = merge(socket, Map.take(params, ["mjml_body", "json_body"]))
    {:reply, %{ok: socket.assigns.changeset.valid?}, socket}
  end

  def handle_event("save", %{"block" => params}, socket) do
    socket = merge(socket, params)

    case ContentBlocks.update(
           socket.assigns.current_project.id,
           socket.assigns.block,
           socket.assigns.changeset.params || %{}
         ) do
      {:ok, block} ->
        {:noreply,
         assign(socket, block: block, changeset: Ecto.Changeset.change(block), saved: true)}

      {:error, changeset} ->
        {:noreply, assign(socket, changeset: changeset, saved: false)}
    end
  end

  @impl true
  def handle_info({:email_editor, params}, socket), do: {:noreply, merge(socket, params)}

  defp merge(socket, params) do
    params = Map.merge(socket.assigns.changeset.params || %{}, params)

    params =
      case params["json_body"] do
        json when is_binary(json) ->
          case Jason.decode(json) do
            {:ok, value} when is_map(value) -> Map.put(params, "json_body", value)
            _ -> Map.put(params, "json_body", nil)
          end

        _ ->
          params
      end

    assign(socket, changeset: ContentBlock.changeset(socket.assigns.block, params), saved: false)
  end
end
