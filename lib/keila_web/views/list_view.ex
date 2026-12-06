defmodule KeilaWeb.ListView do
  use KeilaWeb, :view

  def delivery_label(contact, blocked_ids) do
    cond do
      MapSet.member?(blocked_ids, contact.id) -> gettext("Communication blocked")
      contact.status == :unsubscribed -> gettext("Unsubscribed")
      contact.status == :unreachable -> gettext("Unreachable")
      true -> gettext("Active")
    end
  end
end
