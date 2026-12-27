defmodule MetriOwlWeb.Routes.Support do
  @moduledoc """
  Routes of the Support area (see `MetriOwlWeb.Routes.Public` for the macro contract).

    * `/api/v0/support/*` – app endpoints (machine pipeline, `App-Key` plus installation secret, no CORS):
      `POST register`, `GET|POST conversations`, `GET conversations/:id`, `POST conversations/:id/messages|read|rating`,
      `GET attachments/:id`, `POST announcements/:id/receipt`, `GET announcements/:id/image`, `PUT|DELETE push-token`,
      `DELETE installation` (`MetriOwlWeb.Support.AppController`, `AttachmentController`)
    * `/api/v0/support/anonymous/*` – announcements for apps without an installation id (only `App-Key`):
      `GET announcements`, `GET announcements/:id/image`, `POST announcements/:id/receipt`
      (`MetriOwlWeb.Support.AnonymousController`, `AttachmentController`)

    * `/support` (inbox), `/support/announcements` (announcements; members read, admins manage),
      `/support/blocked` (blocked installations, admins), `/support/:id` (conversation) – members with access to the
      app (editors reply); `/settings/in-app-support` – per-app support settings including the push credentials (admins)
    * `GET /api/support/attachments/:id`, `GET /api/support/announcements/:id/image` – images for the team (session API)
  """

  defmacro public_live, do: quote(do: nil)

  defmacro tenant_live do
    quote do
      live "/support", MetriOwlWeb.SupportLive.Inbox, :index
      live "/support/blocked", MetriOwlWeb.SupportLive.Blocked, :index
      live "/support/announcements", MetriOwlWeb.SupportLive.Announcements, :index
      live "/support/:id", MetriOwlWeb.SupportLive.Show, :show
    end
  end

  defmacro tenant_admin_live do
    quote do
      live "/settings/in-app-support", MetriOwlWeb.SupportLive.Settings, :index
    end
  end

  defmacro server_live, do: quote(do: nil)
  defmacro browser, do: quote(do: nil)

  defmacro session_api do
    quote do
      get "/support/attachments/:id", MetriOwlWeb.Support.TeamAttachmentController, :show
      get "/support/announcements/:id/image", MetriOwlWeb.Support.TeamAttachmentController, :announcement
    end
  end

  defmacro machine_api do
    quote do
      post "/v0/support/register", MetriOwlWeb.Support.AppController, :register
      get "/v0/support/state", MetriOwlWeb.Support.AppController, :state
      get "/v0/support/conversations", MetriOwlWeb.Support.AppController, :index
      post "/v0/support/conversations", MetriOwlWeb.Support.AppController, :create
      get "/v0/support/conversations/:id", MetriOwlWeb.Support.AppController, :show
      post "/v0/support/conversations/:id/messages", MetriOwlWeb.Support.AppController, :message
      post "/v0/support/conversations/:id/read", MetriOwlWeb.Support.AppController, :read
      post "/v0/support/conversations/:id/rating", MetriOwlWeb.Support.AppController, :rating
      get "/v0/support/attachments/:id", MetriOwlWeb.Support.AttachmentController, :show
      post "/v0/support/announcements/:id/receipt", MetriOwlWeb.Support.AppController, :receipt
      get "/v0/support/announcements/:id/image", MetriOwlWeb.Support.AttachmentController, :announcement
      put "/v0/support/push-token", MetriOwlWeb.Support.AppController, :put_push_token
      delete "/v0/support/push-token", MetriOwlWeb.Support.AppController, :delete_push_token
      delete "/v0/support/installation", MetriOwlWeb.Support.AppController, :delete_installation
      get "/v0/support/anonymous/announcements", MetriOwlWeb.Support.AnonymousController, :index

      get "/v0/support/anonymous/announcements/:id/image",
          MetriOwlWeb.Support.AttachmentController,
          :anonymous_announcement

      post "/v0/support/anonymous/announcements/:id/receipt", MetriOwlWeb.Support.AnonymousController, :receipt
    end
  end
end
