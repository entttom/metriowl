defmodule MetriOwl.Support do
  @moduledoc """
  Ash domain `Support` (area `support`): in-app conversations between app users and the team, the data behind the
  team inbox, the diagnostic context of messages and the per-app support settings.

  Resources are listed here; the business logic lives in plain context modules below `MetriOwl.Support.*`. The
  area uses `product_analytics` (app keys, installations, sessions, errors) only through its interface functions
  (`MetriOwl.ProductAnalytics.Signals`, `MetriOwl.ProductAnalytics.Keys`). Data model, policies and interfaces:
  `docs/inventory/support.md`; behaviour: `openspec/changes/add-in-app-support`.

  Interface for other areas: `MetriOwl.Support.Privacy` (deletion with the usage data of an installation or an app).
  """
  use Ash.Domain, otp_app: :metriowl

  resources do
    resource MetriOwl.Support.SupportInstallation
    resource MetriOwl.Support.Conversation
    resource MetriOwl.Support.Message
    resource MetriOwl.Support.Attachment
    resource MetriOwl.Support.ConversationRead
    resource MetriOwl.Support.SupportSetting
    resource MetriOwl.Support.Announcement
    resource MetriOwl.Support.AnnouncementReceipt
    resource MetriOwl.Support.PushCredential
    resource MetriOwl.Support.PushToken
    resource MetriOwl.Support.GithubRepo
  end
end
