defmodule ReviewRelay.Parity.DbSchemaTest do
  # Port of src/scripts/db-test.ts:47-116 (CHECK constraints, foreign keys, the partial App Store index, RESTRICT on
  # app delete) and :133-136 (password hashes; Argon2id instead of scrypt, PORTING decision 1) against a tenant schema.
  use ReviewRelay.DataCase, async: false

  alias ReviewRelay.Repo

  setup do
    prefix = ReviewRelay.Tenancy.prefix(TestTenants.a().id)
    Repo.query!("SET LOCAL search_path TO #{prefix}")
    %{prefix: prefix}
  end

  defp run!(sql), do: Repo.query!(sql)

  # Runs `sql` in a savepoint; true when Postgres rejects it with a constraint violation (any other error – e.g. a
  # typo in the statement – fails the test instead of counting as "rejected"). The test transaction stays usable.
  @violations [:check_violation, :foreign_key_violation, :unique_violation, :restrict_violation, :not_null_violation]
  defp rejected?(sql) do
    Repo.transaction(fn -> Repo.query!(sql) end)
    false
  rescue
    error in [Postgrex.Error] ->
      code = error.postgres && error.postgres.code
      if code in @violations, do: true, else: reraise(error, __STACKTRACE__)
  end

  defp assert_rejected(sql, label), do: assert(rejected?(sql), "#{label} was not enforced: #{sql}")

  test "db-test.ts: CHECK constraints and foreign keys of the tenant schema" do
    run!("INSERT INTO users (id,username,display_name,password_hash,role) VALUES ('u','u','User','x','editor')")

    run!(
      "INSERT INTO notification_channel_preferences (id,user_id,event_type,channel,enabled) VALUES ('n','u','draft_ready','telegram',true)"
    )

    assert_rejected(
      "INSERT INTO notification_channel_preferences (id,user_id,event_type,channel,enabled) VALUES ('bad-channel','u','draft_ready','sms',true)",
      "Notification channel CHECK"
    )

    assert_rejected(
      "INSERT INTO users (id,username,display_name,password_hash,role) VALUES ('bad-user','bad-user','Bad','x','superadmin')",
      "Role CHECK"
    )

    run!(
      "INSERT INTO app_store_connections (id,name,key_id,private_key_encrypted) VALUES ('asc','ASC','key','encrypted')"
    )

    run!("INSERT INTO apps (id,connection_id,apple_id,name) VALUES ('app','asc','123','App')")

    run!(
      "INSERT INTO reviews (id,app_id,apple_review_id,external_review_id,rating,status) VALUES ('review','app','apple-1','apple-1',2,'new')"
    )

    assert_rejected("UPDATE reviews SET source='windows_store' WHERE id='review'", "Review source CHECK")
    assert_rejected("UPDATE reviews SET spam_state='maybe' WHERE id='review'", "Spam state CHECK")

    run!(
      "INSERT INTO known_issues (id,app_id,title,status,severity) VALUES ('known','app','Known','investigating','warning')"
    )

    run!(
      "INSERT INTO incidents (id,app_id,incident_key,title,status,severity,review_count) VALUES ('incident','app','test','Incident','open','warning',1)"
    )

    assert_rejected(
      "UPDATE known_issues SET verification_status='maybe' WHERE id='known'",
      "Known issue verification CHECK"
    )

    assert_rejected("UPDATE incidents SET severity='low' WHERE id='incident'", "Incident severity CHECK")

    run!(
      "INSERT INTO quality_gate_results (id,review_id,status,issues_json,checked_at) VALUES ('gate','review','pass','[]',now())"
    )

    assert_rejected("UPDATE quality_gate_results SET status='unsafe' WHERE id='gate'", "Quality gate CHECK")

    run!("INSERT INTO triage_rules (id,name,priority,route) VALUES ('triage','Triage','urgent','development')")
    assert_rejected("UPDATE triage_rules SET route='sales' WHERE id='triage'", "Triage route CHECK")

    run!(
      "INSERT INTO feature_requests (id,app_id,request_key,title,status) VALUES ('feature','app','watch','Watch','requested')"
    )

    assert_rejected("UPDATE feature_requests SET demand_score=101 WHERE id='feature'", "Feature demand CHECK")

    run!(
      "INSERT INTO known_issue_reviews (id,known_issue_id,review_id,source) VALUES ('kir','known','review','manual')"
    )

    run!("INSERT INTO followup_campaigns (id,known_issue_id,app_id,status) VALUES ('campaign','known','app','pending')")
    assert_rejected("UPDATE followup_campaigns SET status='publishing' WHERE id='campaign'", "Follow-up status CHECK")

    run!(
      "INSERT INTO review_insights (review_id,churn_risk,expectation_gap_json,metadata_feedback_json,billing_sensitive,severity_score,resolution_score,detected_at,updated_at) VALUES ('review',80,'[]','[]',true,90,50,now(),now())"
    )

    assert_rejected("UPDATE review_insights SET churn_risk=101 WHERE review_id='review'", "Churn CHECK")

    run!(
      "INSERT INTO outage_modes (id,app_id,title,status,sla_hours,started_at) VALUES ('outage','app','Outage','active',1,now())"
    )

    assert_rejected("UPDATE outage_modes SET status='paused' WHERE id='outage'", "Outage CHECK")

    run!(
      "INSERT INTO product_decisions (id,entity_type,entity_id,decision) VALUES ('decision','review','review','needs_investigation')"
    )

    assert_rejected("UPDATE product_decisions SET decision='maybe' WHERE id='decision'", "Decision CHECK")
    run!("INSERT INTO feedback_sources (id,name,kind,enabled) VALUES ('source','Beta','beta',true)")
    assert_rejected("UPDATE feedback_sources SET kind='social_media' WHERE id='source'", "Feedback source CHECK")

    run!(
      "INSERT INTO policy_guardrails (app_id,medical_claims,refund_promises,guarantee_promises,liability_admissions,pii_publication,updated_at) VALUES ('app',false,true,true,true,true,now())"
    )

    run!(
      "INSERT INTO knowledge_facts (id,app_id,fact_key,value,source_type,confidence,status) VALUES ('fact','app','x','y','manual',90,'current')"
    )

    assert_rejected("UPDATE knowledge_facts SET confidence=101 WHERE id='fact'", "Fact confidence CHECK")

    run!(
      "INSERT INTO review_v7_insights (review_id,funnel_stage,question_detected,baseline_anomaly_score,country_anomaly_score,updated_at) VALUES ('review','purchase',true,20,30,now())"
    )

    assert_rejected("UPDATE review_v7_insights SET funnel_stage='checkout' WHERE review_id='review'", "Funnel CHECK")

    run!(
      "INSERT INTO release_risk_scores (id,app_id,version,risk_score,components_json,updated_at) VALUES ('risk','app','1.0',50,'{}',now())"
    )

    assert_rejected("UPDATE release_risk_scores SET risk_score=101 WHERE id='risk'", "Release risk CHECK")

    run!(
      "INSERT INTO response_audits (review_id,contradiction_score,stale_score,issues_json,checked_at) VALUES ('review',10,20,'[]',now())"
    )

    assert_rejected("UPDATE response_audits SET stale_score=-1 WHERE review_id='review'", "Response audit CHECK")

    run!(
      "INSERT INTO review_drafts (id,review_id,body,status,source) VALUES ('draft','review','Body','draft','manual_web')"
    )

    run!(
      "INSERT INTO draft_intelligence (draft_id,ai_confidence,fact_coverage,human_effort_score,edit_distance_ratio,prompt_quality_score,detail_json) VALUES ('draft',80,70,20,.2,85,'{}')"
    )

    assert_rejected(
      "UPDATE draft_intelligence SET edit_distance_ratio=2 WHERE draft_id='draft'",
      "Draft intelligence CHECK"
    )

    run!("INSERT INTO simulation_runs (id,simulation_type,config_json,result_json) VALUES ('sim','policy','{}','{}')")
    assert_rejected("UPDATE simulation_runs SET simulation_type='live' WHERE id='sim'", "Simulation CHECK")

    run!(
      "INSERT INTO collaboration_channels (id,kind,name,webhook_encrypted,enabled) VALUES ('channel','slack','Slack','encrypted',true)"
    )

    run!(
      "INSERT INTO collaboration_user_links (id,channel_id,external_user_id,user_id) VALUES ('link','channel','U123','u')"
    )

    assert_rejected(
      "INSERT INTO collaboration_user_links (id,channel_id,external_user_id,user_id) VALUES ('bad-link','missing','U999','u')",
      "Collaboration FK"
    )

    run!("INSERT INTO app_health_scores (app_id,score,components_json,updated_at) VALUES ('app',80,'{}',now())")
    assert_rejected("UPDATE app_health_scores SET score=101 WHERE app_id='app'", "Health score CHECK")

    assert_rejected(
      "INSERT INTO incident_reviews (id,incident_id,review_id) VALUES ('bad-fk','incident','missing')",
      "Foreign key CHECK"
    )
  end

  test "db-test.ts: Android-only apps, partial App Store uniqueness, connection FK and RESTRICT on app delete", %{
    prefix: prefix
  } do
    run!(
      "INSERT INTO app_store_connections (id,name,key_id,private_key_encrypted) VALUES ('asc','ASC','key','encrypted')"
    )

    run!("INSERT INTO apps (id,connection_id,apple_id,name) VALUES ('app','asc','123','App')")

    run!(
      "INSERT INTO apps (id,connection_id,apple_id,name,google_package_name,google_play_enabled) VALUES ('android-1',NULL,NULL,'Android 1','com.example.one',true)"
    )

    run!(
      "INSERT INTO apps (id,connection_id,apple_id,name,google_package_name,google_play_enabled) VALUES ('android-2',NULL,NULL,'Android 2','com.example.two',true)"
    )

    run!(
      "INSERT INTO reviews (id,app_id,apple_review_id,external_review_id,source,rating,status) VALUES ('android-review','android-1','google:g1','g1','google_play',5,'new')"
    )

    assert_rejected(
      "INSERT INTO apps (id,connection_id,apple_id,name) VALUES ('dup-apple','asc','123','Duplicate')",
      "App Store app uniqueness"
    )

    assert_rejected(
      "INSERT INTO apps (id,connection_id,apple_id,name) VALUES ('bad-conn','missing-connection','999','Bad')",
      "App Store connection FK"
    )

    %{rows: columns} =
      Repo.query!(
        "SELECT column_name, is_nullable FROM information_schema.columns WHERE table_schema = $1 AND table_name = 'apps' AND column_name IN ('connection_id','apple_id')",
        [prefix]
      )

    assert Enum.sort(columns) == [["apple_id", "YES"], ["connection_id", "YES"]]

    %{rows: [[indexdef]]} =
      Repo.query!(
        "SELECT indexdef FROM pg_indexes WHERE schemaname = $1 AND indexname = 'apps_connection_apple_unique'",
        [prefix]
      )

    assert indexdef =~ ~r/UNIQUE INDEX .*\(connection_id, apple_id\) WHERE \(connection_id IS NOT NULL\)$/
    assert_rejected("DELETE FROM apps WHERE id='android-1'", "Reviews → apps RESTRICT")
  end

  test "db-test.ts:133-136: password hashes (Argon2id), wrong and malformed hashes, constant-time rejection" do
    alias ReviewRelay.Auth.Passwords

    hash = Passwords.hash("strong-password-123")
    assert hash =~ ~r/^\$argon2id\$v=19\$m=\d+,t=\d+,p=\d+\$/
    assert Passwords.verify("strong-password-123", hash)
    refute Passwords.verify("strong-password-124", hash)
    refute Passwords.verify("x", "garbage")
    refute Passwords.verify("strong-password-123", String.replace(hash, "$argon2id$", "$argon2i$"))
    refute Passwords.verify("strong-password-123", "$argon2id$v=19$m=999999999,t=1,p=1$broken$broken")
    refute Passwords.reject_constant_time("strong-password-999")
    assert_raise ArgumentError, fn -> Passwords.hash("short") end
  end
end
