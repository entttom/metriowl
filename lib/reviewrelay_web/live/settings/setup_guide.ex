defmodule ReviewRelayWeb.SetupGuide do
  @moduledoc """
  Illustrated step-by-step guides for connecting external services:

    * `app_store/1` – App Store Connect API key (Key ID, Issuer ID, .p8 file), onboarding store step
    * `google_play/1` – Google Play service account JSON, onboarding store step
    * `github/1` – GitHub App (manifest registration, installation, repository test), GitHub page

  Each step has a schematic illustration of the vendor page (HTML/CSS mock-ups, theme-aware, no external images);
  the labels inside the mock-ups follow the English vendor UI.
  """
  use Phoenix.Component
  use Gettext, backend: ReviewRelayWeb.Gettext

  alias Phoenix.LiveView.JS

  # Vendor pages (sign-in required) and the vendors' own help pages.
  @links %{
    asc: "https://appstoreconnect.apple.com/access/integrations/api",
    asc_help: "https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api",
    asc_doc: "https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api",
    asc_reviews_help:
      "https://developer.apple.com/help/app-store-connect/monitor-ratings-and-reviews/respond-to-reviews",
    gcp_project: "https://console.cloud.google.com/projectcreate",
    gcp_api: "https://console.cloud.google.com/apis/library/androidpublisher.googleapis.com",
    gcp_reporting_api: "https://console.cloud.google.com/apis/library/playdeveloperreporting.googleapis.com",
    gcp_accounts: "https://console.cloud.google.com/iam-admin/serviceaccounts",
    gcp_keys_help: "https://docs.cloud.google.com/iam/docs/keys-create-delete",
    gcp_policy_help:
      "https://docs.cloud.google.com/resource-manager/docs/organization-policy/restricting-service-accounts",
    play: "https://play.google.com/console",
    play_users_help: "https://support.google.com/googleplay/android-developer/answer/9844686",
    play_api_doc: "https://developers.google.com/android-publisher/getting_started",
    gh_manifest_doc: "https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest",
    gh_install_doc: "https://docs.github.com/en/apps/using-github-apps/installing-your-own-github-app",
    gh_installations: "https://github.com/settings/installations",
    gh_modify_doc: "https://docs.github.com/en/apps/using-github-apps/reviewing-and-modifying-installed-github-apps"
  }
  @sample_json """
  {
    "type": "service_account",
    "project_id": "your-project",
    "private_key_id": "1a2b3c4d…",
    "private_key": "-----BEGIN PRIVATE KEY-----\\n…",
    "client_email": "reviewrelay@your-project.iam.gserviceaccount.com",
    …
  }\
  """

  attr :id, :string, required: true
  attr :submit, :string, default: nil, doc: "label of the form's submit button (default: the onboarding's)"

  def app_store(assigns) do
    assigns = assign(assigns, links: @links, submit: assigns.submit || dgettext("settings", "Connect and test"))

    ~H"""
    <details class="helpDisclosure kgGuide" id={@id} phx-mounted={JS.ignore_attributes("open")}>
      <summary>{dgettext("settings", "Step-by-step guide: how to get the Key ID, Issuer ID and .p8 file")}</summary>
      <div class="kgBody">
        <p class="kgIntro">
          {dgettext(
            "settings",
            "Takes about 3 minutes. You need the Account Holder or Admin role in App Store Connect. The illustrations are schematic and show the English interface."
          )}
        </p>
        <.links>
          <.vendor_link href={@links.asc_doc} docs>{dgettext("settings", "Apple’s official guide")}</.vendor_link>
        </.links>
        <ol class="kgSteps">
          <.step n={1} title={dgettext("settings", "Open the API keys in App Store Connect")}>
            <p>
              {dgettext(
                "settings",
                "Sign in to App Store Connect and open “Users and Access” → “Integrations” → “App Store Connect API”."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "Using the API for the first time? The Account Holder has to click “Request Access” once and accept the terms."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.asc}>{dgettext("settings", "Open App Store Connect")}</.vendor_link>
              <.vendor_link href={@links.asc_help} docs>{dgettext("settings", "Apple Help: App Store Connect API")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "App Store Connect: “Users and Access”, tab “Integrations”, section “App Store Connect API” highlighted."
              )
            }>
              <.window url="appstoreconnect.apple.com/access/integrations/api">
                <div class="kgNav">
                  <span>Apps</span><span>Analytics</span><span>Trends</span><span class="kgHi">Users and Access</span>
                </div>
                <div class="kgTabs"><span>People</span><span>Sandbox</span><span class="kgHi">Integrations</span></div>
                <div class="kgSplit">
                  <div class="kgSide">
                    <span class="kgHi">App Store Connect API</span><span>In-App Purchase</span><span>Shared Secret</span>
                  </div>
                  <div class="kgMain"><span class="kgSkel"></span><span class="kgSkel short"></span></div>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={2} title={dgettext("settings", "Generate a Team Key")}>
            <p>
              {dgettext(
                "settings",
                "On the “Team Keys” tab click “+” (or “Generate API Key”). Enter a name such as ReviewRelay, choose the access “Customer Support” and click “Generate”."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "For reviews “Customer Support” is enough: with it ReviewRelay can read reviews and publish responses. If you also want sales figures and statistics, choose “Sales” instead (payouts need “Finance”). Creating the key itself still requires the Account Holder or Admin role."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.asc}>{dgettext("settings", "Open Team Keys")}</.vendor_link>
              <.vendor_link href={@links.asc_reviews_help} docs>{dgettext("settings", "Apple Help: respond to reviews")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Dialog “Generate API Key” with the name ReviewRelay and the access “Customer Support” highlighted."
              )
            }>
              <.window url="appstoreconnect.apple.com/access/integrations/api">
                <div class="kgDialog">
                  <strong>Generate API Key</strong>
                  <span class="kgLabel">Name</span>
                  <span class="kgInput">ReviewRelay</span>
                  <span class="kgLabel">Access</span>
                  <span class="kgInput kgHi">Customer Support <span class="kgCaret"></span></span>
                  <span class="kgActions"><span class="kgBtn">Cancel</span><span class="kgBtn primary">Generate</span></span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={3} title={dgettext("settings", "Copy the Issuer ID")}>
            <p>
              {dgettext(
                "settings",
                "Above the key list you see the Issuer ID – a long ID with dashes that is the same for every key of your team. Copy it into the “Issuer ID” field below."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.asc}>{dgettext("settings", "Open Team Keys")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext("settings", "Tab “Team Keys”: the Issuer ID above the key list is highlighted, with a Copy button.")
            }>
              <.window url="appstoreconnect.apple.com/access/integrations/api">
                <div class="kgTabs"><span class="kgOn">Team Keys</span><span>Individual Keys</span></div>
                <div class="kgKv kgHi">
                  <span class="kgLabel">Issuer ID</span>
                  <span class="kgMono">a1b2c3d4-5e6f-47a8-9b0c-1d2e3f4a5b6c</span>
                  <span class="kgBtn sm">Copy</span>
                  <span class="kgTag">→ Issuer ID</span>
                </div>
                <div class="kgTable kgDim">
                  <span>Name</span><span>Key ID</span><span>Access</span><span></span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={4} title={dgettext("settings", "Copy the Key ID and download the .p8 file")}>
            <p>
              {dgettext(
                "settings",
                "The new key appears in the list. Copy its Key ID (10 characters) into the “Key ID” field and click “Download API Key”."
              )}
            </p>
            <p class="kgNote warn">
              {dgettext(
                "settings",
                "Apple offers the download only once. Keep the file somewhere safe – if it is lost, revoke the key and generate a new one."
              )}
            </p>
            <p class="kgNote">
              {dgettext("settings", "Tip: the file name AuthKey_<Key ID>.p8 contains the Key ID as well.")}
            </p>
            <:shot label={
              dgettext(
                "settings",
                "Key list with the row ReviewRelay: Key ID 2X9R4HXF34 and the link “Download API Key” are highlighted; the download is called AuthKey_2X9R4HXF34.p8."
              )
            }>
              <.window url="appstoreconnect.apple.com/access/integrations/api">
                <div class="kgTabs"><span class="kgOn">Team Keys</span><span>Individual Keys</span></div>
                <div class="kgTable">
                  <span class="kgTh">Name</span><span class="kgTh">Key ID</span><span class="kgTh kgOpt">Access</span><span class="kgTh"></span>
                  <span>ReviewRelay</span>
                  <span class="kgCell"><span class="kgMono kgHi">2X9R4HXF34</span><span class="kgTag">→ Key ID</span></span>
                  <span class="kgOpt">Customer Support</span>
                  <span class="kgCell"><span class="kgLinkMock kgHi">Download API Key</span><span class="kgTag">→ .p8</span></span>
                </div>
                <div class="kgFile"><span class="kgFileIcon" aria-hidden="true"></span>AuthKey_2X9R4HXF34.p8</div>
              </.window>
            </:shot>
          </.step>

          <.step n={5} title={dgettext("settings", "Enter everything here")}>
            <p>
              {dgettext(
                "settings",
                "Key type “Team API Key”, the Key ID, the Issuer ID and the .p8 file (or its pasted contents) – then “%{button}”. ReviewRelay checks the key with Apple right away.",
                button: @submit
              )}
            </p>
            <:shot label={
              dgettext(
                "settings",
                "Mapping: Issuer ID to the Issuer ID field, Key ID to the Key ID field, AuthKey file to the private key field."
              )
            }>
              <div class="kgMap">
                <span class="kgMapHead">App Store Connect</span><span></span><span class="kgMapHead">ReviewRelay</span>
                <span class="kgMono">a1b2c3d4-…</span><span class="kgArrow" aria-hidden="true"></span><span>Issuer ID</span>
                <span class="kgMono">2X9R4HXF34</span><span class="kgArrow" aria-hidden="true"></span><span>Key ID</span>
                <span class="kgMono">AuthKey_….p8</span><span class="kgArrow" aria-hidden="true"></span><span>{dgettext(
                  "settings",
                  "Private key (.p8 file)"
                )}</span>
              </div>
            </:shot>
          </.step>
        </ol>
        <div class="kgAside">
          <strong>{dgettext("settings", "Individual API Key instead?")}</strong>
          <p>
            {dgettext(
              "settings",
              "Click your name at the top right in App Store Connect → “Edit Profile” → “Individual API Key” → “Generate API Key”. Choose the key type “Individual API Key” here and leave the Issuer ID empty. The key acts with your own user’s permissions."
            )}
          </p>
          <.links>
            <.vendor_link href={@links.asc_doc} docs>{dgettext("settings", "Apple’s guide to individual keys")}</.vendor_link>
          </.links>
        </div>
      </div>
    </details>
    """
  end

  attr :id, :string, required: true

  attr :onboarding, :boolean,
    default: true,
    doc: "false when connecting a store account (the apps are loaded afterwards)"

  def google_play(assigns) do
    assigns =
      assign(assigns,
        links: @links,
        sample_json: @sample_json
      )

    ~H"""
    <details class="helpDisclosure kgGuide" id={@id} phx-mounted={JS.ignore_attributes("open")}>
      <summary>{dgettext("settings", "Step-by-step guide: how to get the service account JSON")}</summary>
      <div class="kgBody">
        <p class="kgIntro">
          {dgettext(
            "settings",
            "Takes about 5 minutes. You need a Google Cloud project (free) and the Admin role in the Play Console. The illustrations are schematic and show the English interface."
          )}
        </p>
        <.links>
          <.vendor_link href={@links.play_api_doc} docs>{dgettext("settings", "Google’s official guide")}</.vendor_link>
        </.links>
        <ol class="kgSteps">
          <.step n={1} title={dgettext("settings", "Enable the Google Play API")}>
            <p>
              {dgettext(
                "settings",
                "Open the Google Cloud Console, select a project at the top (or create one, e.g. “reviewrelay”) and enable the “Google Play Android Developer API”."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.gcp_api}>{dgettext("settings", "Open the API in Google Cloud")}</.vendor_link>
              <.vendor_link href={@links.gcp_project}>{dgettext("settings", "Create a project")}</.vendor_link>
            </.links>
            <p class="kgNote">
              {dgettext(
                "settings",
                "Optional: to load your apps from Google Play instead of entering each package name, also enable the “Google Play Developer Reporting API” in the same project."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.gcp_reporting_api}>{dgettext("settings", "Open the Reporting API in Google Cloud")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Google Cloud API library: “Google Play Android Developer API” with the Enable button highlighted."
              )
            }>
              <.window url="console.cloud.google.com/apis/library/androidpublisher…">
                <div class="kgNav"><span class="kgPill">reviewrelay <span class="kgCaret"></span></span></div>
                <div class="kgApi">
                  <span class="kgApiIcon" aria-hidden="true"></span>
                  <span class="kgApiText"><strong>Google Play Android Developer API</strong><small>Google Enterprise API</small></span>
                </div>
                <span class="kgBtn primary kgHi">Enable</span>
              </.window>
            </:shot>
          </.step>

          <.step n={2} title={dgettext("settings", "Create a service account")}>
            <p>
              {dgettext(
                "settings",
                "Under “IAM & Admin” → “Service Accounts” click “+ Create service account”. Enter a name such as reviewrelay and click “Create and continue”. Skip the optional roles and finish with “Done” – the permissions are granted in the Play Console."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.gcp_accounts}>{dgettext("settings", "Open service accounts")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Form “Create service account” with the name reviewrelay; the email address ending in iam.gserviceaccount.com is highlighted."
              )
            }>
              <.window url="console.cloud.google.com/iam-admin/serviceaccounts/create">
                <div class="kgDialog flat">
                  <strong>Create service account</strong>
                  <span class="kgLabel">Service account name</span>
                  <span class="kgInput">reviewrelay</span>
                  <span class="kgLabel">Email address</span>
                  <span class="kgInput kgMono kgHi">reviewrelay@your-project.iam.gserviceaccount.com</span>
                  <span class="kgActions start"><span class="kgBtn primary">Create and continue</span><span class="kgBtn">Done</span></span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={3} title={dgettext("settings", "Create a JSON key")}>
            <p>
              {dgettext(
                "settings",
                "Open the new service account, switch to the “Keys” tab and choose “Add key” → “Create new key” → “JSON” → “Create”. Your browser downloads a .json file – that is the file ReviewRelay needs."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "Google says key creation is disabled? Then an organization policy blocks it (iam.disableServiceAccountKeyCreation) – an organization admin has to allow it for this project."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.gcp_accounts}>{dgettext("settings", "Open service accounts")}</.vendor_link>
              <.vendor_link href={@links.gcp_keys_help} docs>{dgettext("settings", "Google Help: create keys")}</.vendor_link>
              <.vendor_link href={@links.gcp_policy_help} docs>{dgettext("settings", "Google Help: organization policy")}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Tab “Keys” of the service account: menu “Add key” → “Create new key”, key type JSON selected; the download is a .json file."
              )
            }>
              <.window url="console.cloud.google.com/iam-admin/serviceaccounts/…/keys">
                <div class="kgTabs">
                  <span>Details</span><span>Permissions</span><span class="kgOn kgHi">Keys</span><span>Metrics</span>
                </div>
                <div class="kgMenuWrap">
                  <span class="kgBtn">Add key <span class="kgCaret"></span></span>
                  <span class="kgMenu"><span class="kgHi">Create new key</span><span>Upload existing key</span></span>
                </div>
                <div class="kgRadios">
                  <span class="kgRadio on kgHi">JSON</span><span class="kgRadio">P12</span>
                </div>
                <div class="kgFile"><span class="kgFileIcon" aria-hidden="true"></span>your-project-1a2b3c4d5e6f.json</div>
              </.window>
            </:shot>
          </.step>

          <.step n={4} title={dgettext("settings", "Grant access in the Play Console")}>
            <p>
              {dgettext(
                "settings",
                "In the Play Console open “Users and permissions” → “Invite new users”. Email address: the service account’s address (client_email in the JSON file). Under “App permissions” add your apps and allow “View app information and download bulk reports (read-only)” and “Reply to reviews”. Then click “Invite user” – a service account doesn’t have to accept."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "Google can take a while – sometimes up to 24 hours – until new permissions take effect. If the test fails right away, try again later."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.play}>{dgettext("settings", "Open the Play Console")}</.vendor_link>
              <.vendor_link href={@links.play_users_help} docs>{dgettext(
                "settings",
                "Play Console Help: users and permissions"
              )}</.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "Play Console “Invite new users”: service account email entered, app permissions “View app information” and “Reply to reviews” checked."
              )
            }>
              <.window url="play.google.com/console/…/users-and-permissions/invite">
                <div class="kgDialog flat">
                  <strong>Invite new users</strong>
                  <span class="kgLabel">Email addresses</span>
                  <span class="kgInput kgMono">reviewrelay@your-project.iam.gserviceaccount.com</span>
                  <span class="kgLabel">App permissions · My App</span>
                  <span class="kgChecks kgHi">
                    <span class="kgCheck on">View app information and download bulk reports (read-only)</span>
                    <span class="kgCheck on">Reply to reviews</span>
                    <span class="kgCheck">Release to production …</span>
                  </span>
                  <span class="kgActions"><span class="kgBtn primary">Invite user</span></span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={5} title={dgettext("settings", "Paste the JSON here")}>
            <p>
              {dgettext(
                "settings",
                "Open the downloaded .json file in a text editor, copy the entire contents and paste them into the “Service account JSON” field below."
              )}
              {if @onboarding,
                do: dgettext("settings", "In the next step you add your Android app by its package name."),
                else:
                  dgettext(
                    "settings",
                    "After connecting, ReviewRelay loads the apps this service account can access, and you choose which ones to take over."
                  )}
            </p>
            <:shot label={
              dgettext(
                "settings",
                "Contents of the JSON file with type, client_email and private_key – the whole file is copied."
              )
            }>
              <pre class="kgCode kgHi"><span class="kgTag">→ {dgettext("settings", "copy everything")}</span>{@sample_json}</pre>
            </:shot>
          </.step>
        </ol>
      </div>
    </details>
    """
  end

  attr :id, :string, required: true

  def github(assigns) do
    assigns = assign(assigns, links: @links)

    ~H"""
    <details class="helpDisclosure kgGuide" id={@id} phx-mounted={JS.ignore_attributes("open")}>
      <summary>{dgettext("settings", "Step-by-step guide: connect GitHub")}</summary>
      <div class="kgBody">
        <p class="kgIntro">
          {dgettext(
            "settings",
            "Takes about 3 minutes. You need a GitHub account and, for repositories of an organization, owner rights there. No personal token is needed: ReviewRelay creates its own GitHub App. The illustrations are schematic."
          )}
        </p>
        <.links>
          <.vendor_link href={@links.gh_manifest_doc} docs>
            {dgettext("settings", "GitHub Docs: apps from a manifest")}
          </.vendor_link>
        </.links>
        <ol class="kgSteps">
          <.step n={1} title={dgettext("settings", "Confirm and create the GitHub App")}>
            <p>
              {dgettext(
                "settings",
                "Below, confirm with your password or 2FA code and click “Create GitHub App”. ReviewRelay then sends you to GitHub with everything filled in – name, callback address and the single permission “Issues: Read & Write”."
              )}
            </p>
            <:shot label={
              dgettext(
                "settings",
                "ReviewRelay GitHub page: password confirmation, then the button “Create GitHub App” highlighted."
              )
            }>
              <.window url="…/github">
                <div class="kgDialog flat">
                  <strong>{dgettext("settings", "Set up GitHub App")}</strong>
                  <span class="kgLabel">{dgettext("auth", "Password")}</span>
                  <span class="kgInput">••••••••••</span>
                  <span class="kgActions start">
                    <span class="kgBtn">{dgettext("auth", "Confirm with password or 2FA code")}</span>
                  </span>
                  <span class="kgActions start">
                    <span class="kgBtn primary kgHi">{dgettext("settings", "Create GitHub App")}</span>
                  </span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={2} title={dgettext("settings", "Create the app on GitHub")}>
            <p>
              {dgettext(
                "settings",
                "GitHub shows the prepared app (sign in first if needed). Keep the suggested name ReviewRelay-… – or change it if GitHub reports it as taken – and click “Create GitHub App”. ReviewRelay receives the app’s key automatically and stores it encrypted."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "The app belongs to your personal GitHub account. That is fine for organizations too: in the next step you install it there."
              )}
            </p>
            <:shot label={
              dgettext(
                "settings",
                "GitHub page “Create GitHub App” with the name ReviewRelay-1a2b3c4d and the create button highlighted."
              )
            }>
              <.window url="github.com/settings/apps/new">
                <div class="kgDialog flat">
                  <strong>Create GitHub App</strong>
                  <span class="kgLabel">GitHub App name</span>
                  <span class="kgInput">ReviewRelay-1a2b3c4d</span>
                  <span class="kgLabel">Permissions</span>
                  <span class="kgMuted">Issues: Read and write</span>
                  <span class="kgActions start">
                    <span class="kgBtn primary kgHi">Create GitHub App</span>
                  </span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={3} title={dgettext("settings", "Install it and choose repositories")}>
            <p>
              {dgettext(
                "settings",
                "GitHub continues with “Install ReviewRelay-…”. Choose the account or organization the repositories belong to, select “Only select repositories” and pick the repositories issues should go to. Then click “Install”."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "Not an owner of the organization? GitHub then sends an installation request to the owners – the connection works once one of them approves it."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.gh_install_doc} docs>
                {dgettext("settings", "GitHub Docs: install a GitHub App")}
              </.vendor_link>
            </.links>
            <:shot label={
              dgettext(
                "settings",
                "GitHub installation page: organization your-org, “Only select repositories” with your-org/your-app, and the Install button highlighted."
              )
            }>
              <.window url="github.com/apps/reviewrelay-1a2b3c4d/installations/new">
                <div class="kgDialog flat">
                  <strong>Install ReviewRelay-1a2b3c4d</strong>
                  <span class="kgLabel">Install on</span>
                  <span class="kgInput kgHi">your-org <span class="kgCaret"></span></span>
                  <span class="kgChecks">
                    <span class="kgRadio">All repositories</span>
                    <span class="kgRadio on kgHi">Only select repositories</span>
                  </span>
                  <span class="kgFile"><span class="kgFileIcon" aria-hidden="true"></span>your-org/your-app</span>
                  <span class="kgLabel">Permissions</span>
                  <span class="kgMuted">Read and write access to issues · Read access to metadata</span>
                  <span class="kgActions start"><span class="kgBtn primary kgHi">Install</span></span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={4} title={dgettext("settings", "Test a repository")}>
            <p>
              {dgettext(
                "settings",
                "GitHub sends you back here. Under “Test repository” enter a repository as owner/repository and click “Test connection” – ReviewRelay checks that it can create issues there."
              )}
            </p>
            <:shot label={
              dgettext(
                "settings",
                "ReviewRelay GitHub page: notice “GitHub installation completed”, repository your-org/your-app entered and the test button highlighted."
              )
            }>
              <.window url="…/github?github_setup=1">
                <span class="kgNotice">{dgettext("settings", "GitHub installation completed")}</span>
                <div class="kgDialog flat">
                  <strong>{dgettext("settings", "Test repository")}</strong>
                  <span class="kgLabel">{dgettext("settings", "GitHub repository")}</span>
                  <span class="kgInput kgMono">your-org/your-app</span>
                  <span class="kgActions start">
                    <span class="kgBtn primary kgHi">{dgettext("settings", "Test connection")}</span>
                  </span>
                </div>
              </.window>
            </:shot>
          </.step>

          <.step n={5} title={dgettext("settings", "Assign the repository to your apps")}>
            <p>
              {dgettext(
                "settings",
                "Under Apps, enter the GitHub repository for each app. From then on escalations to development create issues in that repository."
              )}
            </p>
            <p class="kgNote">
              {dgettext(
                "settings",
                "Add a repository later? Choose “Manage repository access” on this page – or on GitHub under Settings › Applications."
              )}
            </p>
            <.links>
              <.vendor_link href={@links.gh_installations}>{dgettext("settings", "Installed GitHub Apps")}</.vendor_link>
              <.vendor_link href={@links.gh_modify_doc} docs>
                {dgettext("settings", "GitHub Docs: change repository access")}
              </.vendor_link>
            </.links>
            <:shot label={
              dgettext("settings", "ReviewRelay app settings with the field “GitHub repository” filled in and highlighted.")
            }>
              <.window url="…/apps">
                <div class="kgDialog flat">
                  <strong>My App</strong>
                  <span class="kgLabel">{dgettext("settings", "GitHub repository")}</span>
                  <span class="kgInput kgMono kgHi">your-org/your-app</span>
                  <span class="kgActions start"><span class="kgBtn primary">{dgettext("settings", "Save")}</span></span>
                </div>
              </.window>
            </:shot>
          </.step>
        </ol>
      </div>
    </details>
    """
  end

  attr :n, :integer, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  slot :shot, required: true do
    attr :label, :string, required: true
  end

  defp step(assigns) do
    ~H"""
    <li class="kgStep">
      <div class="kgText">
        <h4><span class="kgNum" aria-hidden="true">{@n}</span>{@title}</h4>
        {render_slot(@inner_block)}
      </div>
      <figure :for={shot <- @shot} class="kgShot" role="img" aria-label={shot.label}>
        {render_slot(shot)}
      </figure>
    </li>
    """
  end

  attr :url, :string, required: true
  slot :inner_block, required: true

  defp window(assigns) do
    ~H"""
    <div class="kgWin">
      <div class="kgBar"><span class="kgDots"></span><span class="kgUrl">{@url}</span></div>
      <div class="kgPage">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  slot :inner_block, required: true

  defp links(assigns) do
    ~H"""
    <p class="kgLinks">{render_slot(@inner_block)}</p>
    """
  end

  attr :href, :string, required: true
  attr :docs, :boolean, default: false, doc: "a help page of the vendor instead of the vendor console"
  slot :inner_block, required: true

  defp vendor_link(assigns) do
    ~H"""
    <a class={["kgLink", @docs && "docs"]} href={@href} target="_blank" rel="noopener noreferrer">
      {render_slot(@inner_block)}<span aria-hidden="true"> ↗</span><span class="srOnly">{dgettext(
        "settings",
        "(opens in a new tab)"
      )}</span>
    </a>
    """
  end
end
