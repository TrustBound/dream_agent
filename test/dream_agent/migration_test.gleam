//// Verify the public migration interface without a database.

import dream_agent/error.{AgentError}
import dream_agent/failure.{
  FolderNotRead, FutureMigration, InvalidCopyCommand, TimestampInUse,
}
import dream_agent/migration.{Copy, main, run_command, schema_version}
import dream_agent/outcome.{CopyFailed, SchemaOutOfDate}
import dream_errors.{Conflict, Failed, Invalid}
import dream_test/file.{read, write}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/types.{Test}
import dream_test/unit.{type UnitNode, describe, it}
import dream_test/vm.{Halted, Returned, VmOutcome, arguments, new, run}
import dream_uuid.{to_string, v7}
import gleam/option.{None, Some}
import gleam/time/timestamp.{parse_rfc3339}
import snippets/command_copy.{command_copy}
import snippets/copied.{copied}
import snippets/installed.{installed}
import snippets/planned.{planned}

pub type Scenario {
  Normal
  MissingPackage
  MissingSource(folder: String)
}

pub fn run_cli(scenario: Scenario) -> Nil {
  prepare_package(scenario)
  main()
}

pub fn tests() -> TestSuite {
  describe("Application migrations", [
    it("accept exactly the packaged version", fn() {
      // Act
      let actual = installed(schema_version)

      // Assert
      actual
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with(
        "Expected the operation to accept exactly the packaged version",
      )
    }),
    it("reject an older installation", fn() {
      // Act
      let actual = installed(schema_version - 1)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Storage schema is out of date",
          AgentError(
            None,
            None,
            SchemaOutOfDate(schema_version - 1, schema_version),
          ),
        )),
      )
      |> or_fail_with("Expected the operation to reject an older installation")
    }),
    it("reject a newer installation", fn() {
      // Act
      let actual = installed(schema_version + 1)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Storage schema is out of date",
          AgentError(
            None,
            None,
            SchemaOutOfDate(schema_version + 1, schema_version),
          ),
        )),
      )
      |> or_fail_with("Expected the operation to reject a newer installation")
    }),
    it("keep package order across UTC midnight", fn() {
      // Arrange
      let assert Ok(now) = parse_rfc3339("2024-02-29T23:59:59.800Z")

      // Act
      let actual = planned([], at: now)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          Copy(
            "1_sessions_runs_steps.sql",
            "20240229235959-dream_agent_1_sessions_runs_steps.sql",
          ),
          Copy(
            "2_decisions_timers.sql",
            "20240301000000-dream_agent_2_decisions_timers.sql",
          ),
          Copy(
            "3_usage_audit_outbox.sql",
            "20240301000001-dream_agent_3_usage_audit_outbox.sql",
          ),
          Copy(
            "4_journal_transactions.sql",
            "20240301000002-dream_agent_4_journal_transactions.sql",
          ),
          Copy(
            "5_run_ancestry.sql",
            "20240301000003-dream_agent_5_run_ancestry.sql",
          ),
          Copy(
            "6_fork_sources.sql",
            "20240301000004-dream_agent_6_fork_sources.sql",
          ),
          Copy(
            "7_driver_state.sql",
            "20240301000005-dream_agent_7_driver_state.sql",
          ),
          Copy(
            "8_review_evidence.sql",
            "20240301000006-dream_agent_8_review_evidence.sql",
          ),
          Copy(
            "9_topic_delivery.sql",
            "20240301000007-dream_agent_9_topic_delivery.sql",
          ),
          Copy(
            "10_journal_batches.sql",
            "20240301000008-dream_agent_10_journal_batches.sql",
          ),
          Copy(
            "11_provider_state.sql",
            "20240301000009-dream_agent_11_provider_state.sql",
          ),
          Copy(
            "12_fork_edits.sql",
            "20240301000010-dream_agent_12_fork_edits.sql",
          ),
          Copy(
            "13_wakeup_listener.sql",
            "20240301000011-dream_agent_13_wakeup_listener.sql",
          ),
          Copy(
            "14_wakeup_identity.sql",
            "20240301000012-dream_agent_14_wakeup_identity.sql",
          ),
          Copy(
            "15_exposure_terms.sql",
            "20240301000013-dream_agent_15_exposure_terms.sql",
          ),
          Copy(
            "16_helper_journals.sql",
            "20240301000014-dream_agent_16_helper_journals.sql",
          ),
          Copy(
            "17_background_reports.sql",
            "20240301000015-dream_agent_17_background_reports.sql",
          ),
          Copy(
            "18_run_recovery.sql",
            "20240301000016-dream_agent_18_run_recovery.sql",
          ),
          Copy(
            "19_open_decisions.sql",
            "20240301000017-dream_agent_19_open_decisions.sql",
          ),
          Copy(
            "20_save_answers.sql",
            "20240301000018-dream_agent_20_save_answers.sql",
          ),
          Copy(
            "21_consume_answers.sql",
            "20240301000019-dream_agent_21_consume_answers.sql",
          ),
          Copy(
            "22_decision_timers.sql",
            "20240301000020-dream_agent_22_decision_timers.sql",
          ),
          Copy(
            "23_reassign_decisions.sql",
            "20240301000021-dream_agent_23_reassign_decisions.sql",
          ),
          Copy(
            "24_lease_renewal.sql",
            "20240301000022-dream_agent_24_lease_renewal.sql",
          ),
          Copy(
            "25_store_predicates.sql",
            "20240301000023-dream_agent_25_store_predicates.sql",
          ),
          Copy(
            "26_transaction_scope.sql",
            "20240301000024-dream_agent_26_transaction_scope.sql",
          ),
          Copy(
            "27_startup_isolation.sql",
            "20240301000025-dream_agent_27_startup_isolation.sql",
          ),
          Copy(
            "28_tree_audiences.sql",
            "20240301000026-dream_agent_28_tree_audiences.sql",
          ),
          Copy(
            "29_organization_rules.sql",
            "20240301000027-dream_agent_29_organization_rules.sql",
          ),
          Copy(
            "30_workflow_children.sql",
            "20240301000028-dream_agent_30_workflow_children.sql",
          ),
          Copy(
            "31_definition_history.sql",
            "20240301000029-dream_agent_31_definition_history.sql",
          ),
          Copy(
            "32_helper_messages.sql",
            "20240301000030-dream_agent_32_helper_messages.sql",
          ),
          Copy(
            "33_workflow_routes.sql",
            "20240301000031-dream_agent_33_workflow_routes.sql",
          ),
          Copy(
            "34_workflow_observations.sql",
            "20240301000032-dream_agent_34_workflow_observations.sql",
          ),
          Copy(
            "35_team_tasks.sql",
            "20240301000033-dream_agent_35_team_tasks.sql",
          ),
          Copy(
            "36_team_mail.sql",
            "20240301000034-dream_agent_36_team_mail.sql",
          ),
          Copy(
            "37_runtime_drain.sql",
            "20240301000035-dream_agent_37_runtime_drain.sql",
          ),
          Copy(
            "38_process_recovery.sql",
            "20240301000036-dream_agent_38_process_recovery.sql",
          ),
          Copy(
            "39_stand_in_grants.sql",
            "20240301000037-dream_agent_39_stand_in_grants.sql",
          ),
          Copy(
            "40_run_control.sql",
            "20240301000038-dream_agent_40_run_control.sql",
          ),
          Copy(
            "41_session_order.sql",
            "20240301000039-dream_agent_41_session_order.sql",
          ),
          Copy(
            "42_live_evaluation.sql",
            "20240301000040-dream_agent_42_live_evaluation.sql",
          ),
          Copy(
            "43_atomic_publication.sql",
            "20240301000041-dream_agent_43_atomic_publication.sql",
          ),
          Copy(
            "44_claim_tree.sql",
            "20240301000042-dream_agent_44_claim_tree.sql",
          ),
          Copy(
            "45_input_positions.sql",
            "20240301000043-dream_agent_45_input_positions.sql",
          ),
          Copy(
            "46_complete_run.sql",
            "20240301000044-dream_agent_46_complete_run.sql",
          ),
          Copy(
            "47_dispatch_fence.sql",
            "20240301000045-dream_agent_47_dispatch_fence.sql",
          ),
          Copy(
            "48_session_request.sql",
            "20240301000046-dream_agent_48_session_request.sql",
          ),
          Copy(
            "49_park_tree.sql",
            "20240301000047-dream_agent_49_park_tree.sql",
          ),
          Copy(
            "50_eligible_work.sql",
            "20240301000048-dream_agent_50_eligible_work.sql",
          ),
          Copy(
            "51_shared_budget.sql",
            "20240301000049-dream_agent_51_shared_budget.sql",
          ),
          Copy(
            "52_wait_history.sql",
            "20240301000050-dream_agent_52_wait_history.sql",
          ),
          Copy(
            "53_delivery_order.sql",
            "20240301000051-dream_agent_53_delivery_order.sql",
          ),
          Copy(
            "54_review_feedback.sql",
            "20240301000052-dream_agent_54_review_feedback.sql",
          ),
          Copy(
            "55_writer_revision.sql",
            "20240301000053-dream_agent_55_writer_revision.sql",
          ),
          Copy(
            "56_work_receipts.sql",
            "20240301000054-dream_agent_56_work_receipts.sql",
          ),
          Copy(
            "57_model_switches.sql",
            "20240301000055-dream_agent_57_model_switches.sql",
          ),
          Copy(
            "58_mcp_credentials.sql",
            "20240301000056-dream_agent_58_mcp_credentials.sql",
          ),
          Copy(
            "59_mcp_sign_ins.sql",
            "20240301000057-dream_agent_59_mcp_sign_ins.sql",
          ),
          Copy(
            "60_usage_settlement.sql",
            "20240301000058-dream_agent_60_usage_settlement.sql",
          ),
          Copy(
            "61_claim_lookup.sql",
            "20240301000059-dream_agent_61_claim_lookup.sql",
          ),
          Copy(
            "62_required_groups.sql",
            "20240301000100-dream_agent_62_required_groups.sql",
          ),
          Copy(
            "63_standing_rules.sql",
            "20240301000101-dream_agent_63_standing_rules.sql",
          ),
          Copy(
            "64_message_windows.sql",
            "20240301000102-dream_agent_64_message_windows.sql",
          ),
          Copy(
            "65_schedule_ticks.sql",
            "20240301000103-dream_agent_65_schedule_ticks.sql",
          ),
          Copy(
            "66_content_records.sql",
            "20240301000104-dream_agent_66_content_records.sql",
          ),
          Copy(
            "67_claimed_work.sql",
            "20240301000105-dream_agent_67_claimed_work.sql",
          ),
          Copy(
            "68_action_attempts.sql",
            "20240301000106-dream_agent_68_action_attempts.sql",
          ),
          Copy(
            "69_content_restore.sql",
            "20240301000107-dream_agent_69_content_restore.sql",
          ),
          Copy(
            "70_action_evidence.sql",
            "20240301000108-dream_agent_70_action_evidence.sql",
          ),
          Copy(
            "71_approval_history.sql",
            "20240301000109-dream_agent_71_approval_history.sql",
          ),
          Copy(
            "72_goal_judgments.sql",
            "20240301000110-dream_agent_72_goal_judgments.sql",
          ),
          Copy(
            "73_approval_revision.sql",
            "20240301000111-dream_agent_73_approval_revision.sql",
          ),
          Copy(
            "74_approved_dispatch.sql",
            "20240301000112-dream_agent_74_approved_dispatch.sql",
          ),
          Copy(
            "75_dispatch_reviews.sql",
            "20240301000113-dream_agent_75_dispatch_reviews.sql",
          ),
          Copy(
            "76_publication_stages.sql",
            "20240301000114-dream_agent_76_publication_stages.sql",
          ),
          Copy(
            "77_positive_tree_capacity.sql",
            "20240301000115-dream_agent_77_positive_tree_capacity.sql",
          ),
          Copy(
            "78_delivery_binding.sql",
            "20240301000116-dream_agent_78_delivery_binding.sql",
          ),
          Copy(
            "79_tree_depth.sql",
            "20240301000117-dream_agent_79_tree_depth.sql",
          ),
          Copy(
            "80_delivery_tree.sql",
            "20240301000118-dream_agent_80_delivery_tree.sql",
          ),
          Copy(
            "81_message_caps.sql",
            "20240301000119-dream_agent_81_message_caps.sql",
          ),
          Copy(
            "82_subject_resolution.sql",
            "20240301000120-dream_agent_82_subject_resolution.sql",
          ),
          Copy(
            "83_delivery_recovery.sql",
            "20240301000121-dream_agent_83_delivery_recovery.sql",
          ),
          Copy(
            "84_completion_topics.sql",
            "20240301000122-dream_agent_84_completion_topics.sql",
          ),
          Copy(
            "85_message_audit.sql",
            "20240301000123-dream_agent_85_message_audit.sql",
          ),
          Copy(
            "86_ordered_input.sql",
            "20240301000124-dream_agent_86_ordered_input.sql",
          ),
          Copy(
            "87_start_wake.sql",
            "20240301000125-dream_agent_87_start_wake.sql",
          ),
          Copy(
            "88_capacity_reservations.sql",
            "20240301000126-dream_agent_88_capacity_reservations.sql",
          ),
          Copy(
            "89_reserved_start.sql",
            "20240301000127-dream_agent_89_reserved_start.sql",
          ),
          Copy(
            "90_manual_step.sql",
            "20240301000128-dream_agent_90_manual_step.sql",
          ),
          Copy(
            "91_schedule_times.sql",
            "20240301000129-dream_agent_91_schedule_times.sql",
          ),
          Copy(
            "92_mcp_inputs.sql",
            "20240301000130-dream_agent_92_mcp_inputs.sql",
          ),
          Copy(
            "93_sponsor_status.sql",
            "20240301000131-dream_agent_93_sponsor_status.sql",
          ),
          Copy(
            "94_mcp_tasks.sql",
            "20240301000132-dream_agent_94_mcp_tasks.sql",
          ),
          Copy(
            "95_script_notes.sql",
            "20240301000133-dream_agent_95_script_notes.sql",
          ),
          Copy(
            "96_run_memory.sql",
            "20240301000134-dream_agent_96_run_memory.sql",
          ),
          Copy(
            "97_procedure_publications.sql",
            "20240301000135-dream_agent_97_procedure_publications.sql",
          ),
          Copy(
            "98_workflow_migration.sql",
            "20240301000136-dream_agent_98_workflow_migration.sql",
          ),
          Copy(
            "99_content_copies.sql",
            "20240301000137-dream_agent_99_content_copies.sql",
          ),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to keep package order across UTC midnight",
      )
    }),
    it(
      "recognize prior copies independently of their timestamps and suffixes",
      fn() {
        // Arrange
        let assert Ok(now) = parse_rfc3339("2024-02-29T23:59:59.800Z")
        let names = [
          "20240101000005-dream_agent_5_older.sql",
          "20240101000006-dream_agent_6_older.sql",
          "20240101000007-dream_agent_7_older.sql",
          "20240101000008-dream_agent_8_older.sql",
          "20240101000009-dream_agent_9_older.sql",
          "20240101000010-dream_agent_10_older.sql",
          "20240101000011-dream_agent_11_older.sql",
          "20240101000012-dream_agent_12_older.sql",
          "20240101000013-dream_agent_13_older.sql",
          "20240101000014-dream_agent_14_older.sql",
          "20240101000015-dream_agent_15_older.sql",
          "20240101000016-dream_agent_16_older.sql",
          "20240101000017-dream_agent_17_older.sql",
          "20240101000018-dream_agent_18_older.sql",
          "20240101000019-dream_agent_19_older.sql",
          "20240101000020-dream_agent_20_older.sql",
          "20240101000021-dream_agent_21_older.sql",
          "20240101000022-dream_agent_22_older.sql",
          "20240101000023-dream_agent_23_older.sql",
          "20240101000024-dream_agent_24_older.sql",
          "20240101000025-dream_agent_25_older.sql",
          "20240101000026-dream_agent_26_older.sql",
          "20240101000027-dream_agent_27_older.sql",
          "20240101000028-dream_agent_28_older.sql",
          "20240101000029-dream_agent_29_older.sql",
          "20240101000030-dream_agent_30_older.sql",
          "20240101000031-dream_agent_31_older.sql",
          "20240101000032-dream_agent_32_older.sql",
          "20240101000033-dream_agent_33_older.sql",
          "20240101000034-dream_agent_34_older.sql",
          "20240101000035-dream_agent_35_older.sql",
          "20240101000036-dream_agent_36_older.sql",
          "20240101000037-dream_agent_37_older.sql",
          "20240101000038-dream_agent_38_older.sql",
          "20240101000039-dream_agent_39_older.sql",
          "20240101000040-dream_agent_40_older.sql",
          "20240101000041-dream_agent_41_older.sql",
          "20240101000042-dream_agent_42_older.sql",
          "20240101000043-dream_agent_43_older.sql",
          "20240101000044-dream_agent_44_older.sql",
          "20240101000045-dream_agent_45_older.sql",
          "20240101000046-dream_agent_46_older.sql",
          "20240101000047-dream_agent_47_older.sql",
          "20240101000048-dream_agent_48_older.sql",
          "20240101000049-dream_agent_49_older.sql",
          "20240101000050-dream_agent_50_older.sql",
          "20240101000051-dream_agent_51_older.sql",
          "20240101000052-dream_agent_52_older.sql",
          "20240101000053-dream_agent_53_older.sql",
          "20240101000054-dream_agent_54_older.sql",
          "20240101000055-dream_agent_55_older.sql",
          "20240101000056-dream_agent_56_older.sql",
          "20240101000057-dream_agent_57_older.sql",
          "20240101000058-dream_agent_58_older.sql",
          "20240101000059-dream_agent_59_older.sql",
          "20240101000100-dream_agent_60_older.sql",
          "20240101000101-dream_agent_61_older.sql",
          "20240101000102-dream_agent_62_older.sql",
          "20240101000103-dream_agent_63_older.sql",
          "20240101000104-dream_agent_64_older.sql",
          "20240101000105-dream_agent_65_older.sql",
          "20240101000106-dream_agent_66_older.sql",
          "20240101000107-dream_agent_67_older.sql",
          "20240101000108-dream_agent_68_older.sql",
          "20240101000109-dream_agent_69_older.sql",
          "20240101000110-dream_agent_70_older.sql",
          "20240101000111-dream_agent_71_older.sql",
          "20240101000112-dream_agent_72_older.sql",
          "20240101000113-dream_agent_73_older.sql",
          "20240101000114-dream_agent_74_older.sql",
          "20240101000115-dream_agent_75_older.sql",
          "20240101000116-dream_agent_76_older.sql",
          "20240101000117-dream_agent_77_older.sql",
          "20240101000118-dream_agent_78_older.sql",
          "20240101000119-dream_agent_79_older.sql",
          "20240101000120-dream_agent_80_older.sql",
          "20240101000121-dream_agent_81_older.sql",
          "20240101000122-dream_agent_82_older.sql",
          "20240101000123-dream_agent_83_older.sql",
          "20240101000124-dream_agent_84_older.sql",
          "20240101000125-dream_agent_85_older.sql",
          "20240101000126-dream_agent_86_older.sql",
          "20240101000127-dream_agent_87_older.sql",
          "20240101000128-dream_agent_88_older.sql",
          "20240101000129-dream_agent_89_older.sql",
          "20240101000130-dream_agent_90_older.sql",
          "20240101000131-dream_agent_91_older.sql",
          "20240101000132-dream_agent_92_older.sql",
          "20240101000133-dream_agent_93_older.sql",
          "20240101000134-dream_agent_94_older.sql",
          "20240101000135-dream_agent_95_older.sql",
          "20240101000136-dream_agent_96_older.sql",
          "20240101000137-dream_agent_97_older.sql",
          "20240101000138-dream_agent_98_older.sql",
          "20240101000139-dream_agent_99_older.sql",
          "20240101000000-dream_agent_1_earlier.sql",
          "20240101000001-dream_agent_2_old_name.sql",
          "20240101000002-dream_agent_3_other.sql",
          "20240101000003-dream_agent_4_other.sql",
        ]

        // Act
        let actual = planned(names, at: now)

        // Assert
        actual
        |> should
        |> be_equal(Ok([]))
        |> or_fail_with(
          "Expected the operation to recognize prior copies independently of their timestamps and suffixes",
        )
      },
    ),
    it("append only newer migrations to the folder", fn() {
      // Arrange
      let assert Ok(now) = parse_rfc3339("2024-02-29T23:59:59.800Z")
      let names = [
        "20240101000002-widgets.sql",
        "20240101000001-dream_agent_2_other.sql",
        "20240101000000-dream_agent_1_old_name.sql",
      ]

      // Act
      let actual = planned(names, at: now)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          Copy(
            "3_usage_audit_outbox.sql",
            "20240229235959-dream_agent_3_usage_audit_outbox.sql",
          ),
          Copy(
            "4_journal_transactions.sql",
            "20240301000000-dream_agent_4_journal_transactions.sql",
          ),
          Copy(
            "5_run_ancestry.sql",
            "20240301000001-dream_agent_5_run_ancestry.sql",
          ),
          Copy(
            "6_fork_sources.sql",
            "20240301000002-dream_agent_6_fork_sources.sql",
          ),
          Copy(
            "7_driver_state.sql",
            "20240301000003-dream_agent_7_driver_state.sql",
          ),
          Copy(
            "8_review_evidence.sql",
            "20240301000004-dream_agent_8_review_evidence.sql",
          ),
          Copy(
            "9_topic_delivery.sql",
            "20240301000005-dream_agent_9_topic_delivery.sql",
          ),
          Copy(
            "10_journal_batches.sql",
            "20240301000006-dream_agent_10_journal_batches.sql",
          ),
          Copy(
            "11_provider_state.sql",
            "20240301000007-dream_agent_11_provider_state.sql",
          ),
          Copy(
            "12_fork_edits.sql",
            "20240301000008-dream_agent_12_fork_edits.sql",
          ),
          Copy(
            "13_wakeup_listener.sql",
            "20240301000009-dream_agent_13_wakeup_listener.sql",
          ),
          Copy(
            "14_wakeup_identity.sql",
            "20240301000010-dream_agent_14_wakeup_identity.sql",
          ),
          Copy(
            "15_exposure_terms.sql",
            "20240301000011-dream_agent_15_exposure_terms.sql",
          ),
          Copy(
            "16_helper_journals.sql",
            "20240301000012-dream_agent_16_helper_journals.sql",
          ),
          Copy(
            "17_background_reports.sql",
            "20240301000013-dream_agent_17_background_reports.sql",
          ),
          Copy(
            "18_run_recovery.sql",
            "20240301000014-dream_agent_18_run_recovery.sql",
          ),
          Copy(
            "19_open_decisions.sql",
            "20240301000015-dream_agent_19_open_decisions.sql",
          ),
          Copy(
            "20_save_answers.sql",
            "20240301000016-dream_agent_20_save_answers.sql",
          ),
          Copy(
            "21_consume_answers.sql",
            "20240301000017-dream_agent_21_consume_answers.sql",
          ),
          Copy(
            "22_decision_timers.sql",
            "20240301000018-dream_agent_22_decision_timers.sql",
          ),
          Copy(
            "23_reassign_decisions.sql",
            "20240301000019-dream_agent_23_reassign_decisions.sql",
          ),
          Copy(
            "24_lease_renewal.sql",
            "20240301000020-dream_agent_24_lease_renewal.sql",
          ),
          Copy(
            "25_store_predicates.sql",
            "20240301000021-dream_agent_25_store_predicates.sql",
          ),
          Copy(
            "26_transaction_scope.sql",
            "20240301000022-dream_agent_26_transaction_scope.sql",
          ),
          Copy(
            "27_startup_isolation.sql",
            "20240301000023-dream_agent_27_startup_isolation.sql",
          ),
          Copy(
            "28_tree_audiences.sql",
            "20240301000024-dream_agent_28_tree_audiences.sql",
          ),
          Copy(
            "29_organization_rules.sql",
            "20240301000025-dream_agent_29_organization_rules.sql",
          ),
          Copy(
            "30_workflow_children.sql",
            "20240301000026-dream_agent_30_workflow_children.sql",
          ),
          Copy(
            "31_definition_history.sql",
            "20240301000027-dream_agent_31_definition_history.sql",
          ),
          Copy(
            "32_helper_messages.sql",
            "20240301000028-dream_agent_32_helper_messages.sql",
          ),
          Copy(
            "33_workflow_routes.sql",
            "20240301000029-dream_agent_33_workflow_routes.sql",
          ),
          Copy(
            "34_workflow_observations.sql",
            "20240301000030-dream_agent_34_workflow_observations.sql",
          ),
          Copy(
            "35_team_tasks.sql",
            "20240301000031-dream_agent_35_team_tasks.sql",
          ),
          Copy(
            "36_team_mail.sql",
            "20240301000032-dream_agent_36_team_mail.sql",
          ),
          Copy(
            "37_runtime_drain.sql",
            "20240301000033-dream_agent_37_runtime_drain.sql",
          ),
          Copy(
            "38_process_recovery.sql",
            "20240301000034-dream_agent_38_process_recovery.sql",
          ),
          Copy(
            "39_stand_in_grants.sql",
            "20240301000035-dream_agent_39_stand_in_grants.sql",
          ),
          Copy(
            "40_run_control.sql",
            "20240301000036-dream_agent_40_run_control.sql",
          ),
          Copy(
            "41_session_order.sql",
            "20240301000037-dream_agent_41_session_order.sql",
          ),
          Copy(
            "42_live_evaluation.sql",
            "20240301000038-dream_agent_42_live_evaluation.sql",
          ),
          Copy(
            "43_atomic_publication.sql",
            "20240301000039-dream_agent_43_atomic_publication.sql",
          ),
          Copy(
            "44_claim_tree.sql",
            "20240301000040-dream_agent_44_claim_tree.sql",
          ),
          Copy(
            "45_input_positions.sql",
            "20240301000041-dream_agent_45_input_positions.sql",
          ),
          Copy(
            "46_complete_run.sql",
            "20240301000042-dream_agent_46_complete_run.sql",
          ),
          Copy(
            "47_dispatch_fence.sql",
            "20240301000043-dream_agent_47_dispatch_fence.sql",
          ),
          Copy(
            "48_session_request.sql",
            "20240301000044-dream_agent_48_session_request.sql",
          ),
          Copy(
            "49_park_tree.sql",
            "20240301000045-dream_agent_49_park_tree.sql",
          ),
          Copy(
            "50_eligible_work.sql",
            "20240301000046-dream_agent_50_eligible_work.sql",
          ),
          Copy(
            "51_shared_budget.sql",
            "20240301000047-dream_agent_51_shared_budget.sql",
          ),
          Copy(
            "52_wait_history.sql",
            "20240301000048-dream_agent_52_wait_history.sql",
          ),
          Copy(
            "53_delivery_order.sql",
            "20240301000049-dream_agent_53_delivery_order.sql",
          ),
          Copy(
            "54_review_feedback.sql",
            "20240301000050-dream_agent_54_review_feedback.sql",
          ),
          Copy(
            "55_writer_revision.sql",
            "20240301000051-dream_agent_55_writer_revision.sql",
          ),
          Copy(
            "56_work_receipts.sql",
            "20240301000052-dream_agent_56_work_receipts.sql",
          ),
          Copy(
            "57_model_switches.sql",
            "20240301000053-dream_agent_57_model_switches.sql",
          ),
          Copy(
            "58_mcp_credentials.sql",
            "20240301000054-dream_agent_58_mcp_credentials.sql",
          ),
          Copy(
            "59_mcp_sign_ins.sql",
            "20240301000055-dream_agent_59_mcp_sign_ins.sql",
          ),
          Copy(
            "60_usage_settlement.sql",
            "20240301000056-dream_agent_60_usage_settlement.sql",
          ),
          Copy(
            "61_claim_lookup.sql",
            "20240301000057-dream_agent_61_claim_lookup.sql",
          ),
          Copy(
            "62_required_groups.sql",
            "20240301000058-dream_agent_62_required_groups.sql",
          ),
          Copy(
            "63_standing_rules.sql",
            "20240301000059-dream_agent_63_standing_rules.sql",
          ),
          Copy(
            "64_message_windows.sql",
            "20240301000100-dream_agent_64_message_windows.sql",
          ),
          Copy(
            "65_schedule_ticks.sql",
            "20240301000101-dream_agent_65_schedule_ticks.sql",
          ),
          Copy(
            "66_content_records.sql",
            "20240301000102-dream_agent_66_content_records.sql",
          ),
          Copy(
            "67_claimed_work.sql",
            "20240301000103-dream_agent_67_claimed_work.sql",
          ),
          Copy(
            "68_action_attempts.sql",
            "20240301000104-dream_agent_68_action_attempts.sql",
          ),
          Copy(
            "69_content_restore.sql",
            "20240301000105-dream_agent_69_content_restore.sql",
          ),
          Copy(
            "70_action_evidence.sql",
            "20240301000106-dream_agent_70_action_evidence.sql",
          ),
          Copy(
            "71_approval_history.sql",
            "20240301000107-dream_agent_71_approval_history.sql",
          ),
          Copy(
            "72_goal_judgments.sql",
            "20240301000108-dream_agent_72_goal_judgments.sql",
          ),
          Copy(
            "73_approval_revision.sql",
            "20240301000109-dream_agent_73_approval_revision.sql",
          ),
          Copy(
            "74_approved_dispatch.sql",
            "20240301000110-dream_agent_74_approved_dispatch.sql",
          ),
          Copy(
            "75_dispatch_reviews.sql",
            "20240301000111-dream_agent_75_dispatch_reviews.sql",
          ),
          Copy(
            "76_publication_stages.sql",
            "20240301000112-dream_agent_76_publication_stages.sql",
          ),
          Copy(
            "77_positive_tree_capacity.sql",
            "20240301000113-dream_agent_77_positive_tree_capacity.sql",
          ),
          Copy(
            "78_delivery_binding.sql",
            "20240301000114-dream_agent_78_delivery_binding.sql",
          ),
          Copy(
            "79_tree_depth.sql",
            "20240301000115-dream_agent_79_tree_depth.sql",
          ),
          Copy(
            "80_delivery_tree.sql",
            "20240301000116-dream_agent_80_delivery_tree.sql",
          ),
          Copy(
            "81_message_caps.sql",
            "20240301000117-dream_agent_81_message_caps.sql",
          ),
          Copy(
            "82_subject_resolution.sql",
            "20240301000118-dream_agent_82_subject_resolution.sql",
          ),
          Copy(
            "83_delivery_recovery.sql",
            "20240301000119-dream_agent_83_delivery_recovery.sql",
          ),
          Copy(
            "84_completion_topics.sql",
            "20240301000120-dream_agent_84_completion_topics.sql",
          ),
          Copy(
            "85_message_audit.sql",
            "20240301000121-dream_agent_85_message_audit.sql",
          ),
          Copy(
            "86_ordered_input.sql",
            "20240301000122-dream_agent_86_ordered_input.sql",
          ),
          Copy(
            "87_start_wake.sql",
            "20240301000123-dream_agent_87_start_wake.sql",
          ),
          Copy(
            "88_capacity_reservations.sql",
            "20240301000124-dream_agent_88_capacity_reservations.sql",
          ),
          Copy(
            "89_reserved_start.sql",
            "20240301000125-dream_agent_89_reserved_start.sql",
          ),
          Copy(
            "90_manual_step.sql",
            "20240301000126-dream_agent_90_manual_step.sql",
          ),
          Copy(
            "91_schedule_times.sql",
            "20240301000127-dream_agent_91_schedule_times.sql",
          ),
          Copy(
            "92_mcp_inputs.sql",
            "20240301000128-dream_agent_92_mcp_inputs.sql",
          ),
          Copy(
            "93_sponsor_status.sql",
            "20240301000129-dream_agent_93_sponsor_status.sql",
          ),
          Copy(
            "94_mcp_tasks.sql",
            "20240301000130-dream_agent_94_mcp_tasks.sql",
          ),
          Copy(
            "95_script_notes.sql",
            "20240301000131-dream_agent_95_script_notes.sql",
          ),
          Copy(
            "96_run_memory.sql",
            "20240301000132-dream_agent_96_run_memory.sql",
          ),
          Copy(
            "97_procedure_publications.sql",
            "20240301000133-dream_agent_97_procedure_publications.sql",
          ),
          Copy(
            "98_workflow_migration.sql",
            "20240301000134-dream_agent_98_workflow_migration.sql",
          ),
          Copy(
            "99_content_copies.sql",
            "20240301000135-dream_agent_99_content_copies.sql",
          ),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to append only newer migrations to the folder",
      )
    }),
    it("ignore unrelated names and invalid dates", fn() {
      // Arrange
      let assert Ok(now) = parse_rfc3339("2024-02-29T23:59:59.800Z")
      let names = [
        ".gitkeep",
        "file-copy.sql",
        "20991301000000-bad.sql",
        "20990101000000-old.txt",
        "20240101000000-dream_agent_tools_v1.sql",
        "20240101000000-dream_agent_2.sql",
      ]

      // Act
      let actual = planned(names, at: now)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok([
          Copy(
            "1_sessions_runs_steps.sql",
            "20240229235959-dream_agent_1_sessions_runs_steps.sql",
          ),
          Copy(
            "2_decisions_timers.sql",
            "20240301000000-dream_agent_2_decisions_timers.sql",
          ),
          Copy(
            "3_usage_audit_outbox.sql",
            "20240301000001-dream_agent_3_usage_audit_outbox.sql",
          ),
          Copy(
            "4_journal_transactions.sql",
            "20240301000002-dream_agent_4_journal_transactions.sql",
          ),
          Copy(
            "5_run_ancestry.sql",
            "20240301000003-dream_agent_5_run_ancestry.sql",
          ),
          Copy(
            "6_fork_sources.sql",
            "20240301000004-dream_agent_6_fork_sources.sql",
          ),
          Copy(
            "7_driver_state.sql",
            "20240301000005-dream_agent_7_driver_state.sql",
          ),
          Copy(
            "8_review_evidence.sql",
            "20240301000006-dream_agent_8_review_evidence.sql",
          ),
          Copy(
            "9_topic_delivery.sql",
            "20240301000007-dream_agent_9_topic_delivery.sql",
          ),
          Copy(
            "10_journal_batches.sql",
            "20240301000008-dream_agent_10_journal_batches.sql",
          ),
          Copy(
            "11_provider_state.sql",
            "20240301000009-dream_agent_11_provider_state.sql",
          ),
          Copy(
            "12_fork_edits.sql",
            "20240301000010-dream_agent_12_fork_edits.sql",
          ),
          Copy(
            "13_wakeup_listener.sql",
            "20240301000011-dream_agent_13_wakeup_listener.sql",
          ),
          Copy(
            "14_wakeup_identity.sql",
            "20240301000012-dream_agent_14_wakeup_identity.sql",
          ),
          Copy(
            "15_exposure_terms.sql",
            "20240301000013-dream_agent_15_exposure_terms.sql",
          ),
          Copy(
            "16_helper_journals.sql",
            "20240301000014-dream_agent_16_helper_journals.sql",
          ),
          Copy(
            "17_background_reports.sql",
            "20240301000015-dream_agent_17_background_reports.sql",
          ),
          Copy(
            "18_run_recovery.sql",
            "20240301000016-dream_agent_18_run_recovery.sql",
          ),
          Copy(
            "19_open_decisions.sql",
            "20240301000017-dream_agent_19_open_decisions.sql",
          ),
          Copy(
            "20_save_answers.sql",
            "20240301000018-dream_agent_20_save_answers.sql",
          ),
          Copy(
            "21_consume_answers.sql",
            "20240301000019-dream_agent_21_consume_answers.sql",
          ),
          Copy(
            "22_decision_timers.sql",
            "20240301000020-dream_agent_22_decision_timers.sql",
          ),
          Copy(
            "23_reassign_decisions.sql",
            "20240301000021-dream_agent_23_reassign_decisions.sql",
          ),
          Copy(
            "24_lease_renewal.sql",
            "20240301000022-dream_agent_24_lease_renewal.sql",
          ),
          Copy(
            "25_store_predicates.sql",
            "20240301000023-dream_agent_25_store_predicates.sql",
          ),
          Copy(
            "26_transaction_scope.sql",
            "20240301000024-dream_agent_26_transaction_scope.sql",
          ),
          Copy(
            "27_startup_isolation.sql",
            "20240301000025-dream_agent_27_startup_isolation.sql",
          ),
          Copy(
            "28_tree_audiences.sql",
            "20240301000026-dream_agent_28_tree_audiences.sql",
          ),
          Copy(
            "29_organization_rules.sql",
            "20240301000027-dream_agent_29_organization_rules.sql",
          ),
          Copy(
            "30_workflow_children.sql",
            "20240301000028-dream_agent_30_workflow_children.sql",
          ),
          Copy(
            "31_definition_history.sql",
            "20240301000029-dream_agent_31_definition_history.sql",
          ),
          Copy(
            "32_helper_messages.sql",
            "20240301000030-dream_agent_32_helper_messages.sql",
          ),
          Copy(
            "33_workflow_routes.sql",
            "20240301000031-dream_agent_33_workflow_routes.sql",
          ),
          Copy(
            "34_workflow_observations.sql",
            "20240301000032-dream_agent_34_workflow_observations.sql",
          ),
          Copy(
            "35_team_tasks.sql",
            "20240301000033-dream_agent_35_team_tasks.sql",
          ),
          Copy(
            "36_team_mail.sql",
            "20240301000034-dream_agent_36_team_mail.sql",
          ),
          Copy(
            "37_runtime_drain.sql",
            "20240301000035-dream_agent_37_runtime_drain.sql",
          ),
          Copy(
            "38_process_recovery.sql",
            "20240301000036-dream_agent_38_process_recovery.sql",
          ),
          Copy(
            "39_stand_in_grants.sql",
            "20240301000037-dream_agent_39_stand_in_grants.sql",
          ),
          Copy(
            "40_run_control.sql",
            "20240301000038-dream_agent_40_run_control.sql",
          ),
          Copy(
            "41_session_order.sql",
            "20240301000039-dream_agent_41_session_order.sql",
          ),
          Copy(
            "42_live_evaluation.sql",
            "20240301000040-dream_agent_42_live_evaluation.sql",
          ),
          Copy(
            "43_atomic_publication.sql",
            "20240301000041-dream_agent_43_atomic_publication.sql",
          ),
          Copy(
            "44_claim_tree.sql",
            "20240301000042-dream_agent_44_claim_tree.sql",
          ),
          Copy(
            "45_input_positions.sql",
            "20240301000043-dream_agent_45_input_positions.sql",
          ),
          Copy(
            "46_complete_run.sql",
            "20240301000044-dream_agent_46_complete_run.sql",
          ),
          Copy(
            "47_dispatch_fence.sql",
            "20240301000045-dream_agent_47_dispatch_fence.sql",
          ),
          Copy(
            "48_session_request.sql",
            "20240301000046-dream_agent_48_session_request.sql",
          ),
          Copy(
            "49_park_tree.sql",
            "20240301000047-dream_agent_49_park_tree.sql",
          ),
          Copy(
            "50_eligible_work.sql",
            "20240301000048-dream_agent_50_eligible_work.sql",
          ),
          Copy(
            "51_shared_budget.sql",
            "20240301000049-dream_agent_51_shared_budget.sql",
          ),
          Copy(
            "52_wait_history.sql",
            "20240301000050-dream_agent_52_wait_history.sql",
          ),
          Copy(
            "53_delivery_order.sql",
            "20240301000051-dream_agent_53_delivery_order.sql",
          ),
          Copy(
            "54_review_feedback.sql",
            "20240301000052-dream_agent_54_review_feedback.sql",
          ),
          Copy(
            "55_writer_revision.sql",
            "20240301000053-dream_agent_55_writer_revision.sql",
          ),
          Copy(
            "56_work_receipts.sql",
            "20240301000054-dream_agent_56_work_receipts.sql",
          ),
          Copy(
            "57_model_switches.sql",
            "20240301000055-dream_agent_57_model_switches.sql",
          ),
          Copy(
            "58_mcp_credentials.sql",
            "20240301000056-dream_agent_58_mcp_credentials.sql",
          ),
          Copy(
            "59_mcp_sign_ins.sql",
            "20240301000057-dream_agent_59_mcp_sign_ins.sql",
          ),
          Copy(
            "60_usage_settlement.sql",
            "20240301000058-dream_agent_60_usage_settlement.sql",
          ),
          Copy(
            "61_claim_lookup.sql",
            "20240301000059-dream_agent_61_claim_lookup.sql",
          ),
          Copy(
            "62_required_groups.sql",
            "20240301000100-dream_agent_62_required_groups.sql",
          ),
          Copy(
            "63_standing_rules.sql",
            "20240301000101-dream_agent_63_standing_rules.sql",
          ),
          Copy(
            "64_message_windows.sql",
            "20240301000102-dream_agent_64_message_windows.sql",
          ),
          Copy(
            "65_schedule_ticks.sql",
            "20240301000103-dream_agent_65_schedule_ticks.sql",
          ),
          Copy(
            "66_content_records.sql",
            "20240301000104-dream_agent_66_content_records.sql",
          ),
          Copy(
            "67_claimed_work.sql",
            "20240301000105-dream_agent_67_claimed_work.sql",
          ),
          Copy(
            "68_action_attempts.sql",
            "20240301000106-dream_agent_68_action_attempts.sql",
          ),
          Copy(
            "69_content_restore.sql",
            "20240301000107-dream_agent_69_content_restore.sql",
          ),
          Copy(
            "70_action_evidence.sql",
            "20240301000108-dream_agent_70_action_evidence.sql",
          ),
          Copy(
            "71_approval_history.sql",
            "20240301000109-dream_agent_71_approval_history.sql",
          ),
          Copy(
            "72_goal_judgments.sql",
            "20240301000110-dream_agent_72_goal_judgments.sql",
          ),
          Copy(
            "73_approval_revision.sql",
            "20240301000111-dream_agent_73_approval_revision.sql",
          ),
          Copy(
            "74_approved_dispatch.sql",
            "20240301000112-dream_agent_74_approved_dispatch.sql",
          ),
          Copy(
            "75_dispatch_reviews.sql",
            "20240301000113-dream_agent_75_dispatch_reviews.sql",
          ),
          Copy(
            "76_publication_stages.sql",
            "20240301000114-dream_agent_76_publication_stages.sql",
          ),
          Copy(
            "77_positive_tree_capacity.sql",
            "20240301000115-dream_agent_77_positive_tree_capacity.sql",
          ),
          Copy(
            "78_delivery_binding.sql",
            "20240301000116-dream_agent_78_delivery_binding.sql",
          ),
          Copy(
            "79_tree_depth.sql",
            "20240301000117-dream_agent_79_tree_depth.sql",
          ),
          Copy(
            "80_delivery_tree.sql",
            "20240301000118-dream_agent_80_delivery_tree.sql",
          ),
          Copy(
            "81_message_caps.sql",
            "20240301000119-dream_agent_81_message_caps.sql",
          ),
          Copy(
            "82_subject_resolution.sql",
            "20240301000120-dream_agent_82_subject_resolution.sql",
          ),
          Copy(
            "83_delivery_recovery.sql",
            "20240301000121-dream_agent_83_delivery_recovery.sql",
          ),
          Copy(
            "84_completion_topics.sql",
            "20240301000122-dream_agent_84_completion_topics.sql",
          ),
          Copy(
            "85_message_audit.sql",
            "20240301000123-dream_agent_85_message_audit.sql",
          ),
          Copy(
            "86_ordered_input.sql",
            "20240301000124-dream_agent_86_ordered_input.sql",
          ),
          Copy(
            "87_start_wake.sql",
            "20240301000125-dream_agent_87_start_wake.sql",
          ),
          Copy(
            "88_capacity_reservations.sql",
            "20240301000126-dream_agent_88_capacity_reservations.sql",
          ),
          Copy(
            "89_reserved_start.sql",
            "20240301000127-dream_agent_89_reserved_start.sql",
          ),
          Copy(
            "90_manual_step.sql",
            "20240301000128-dream_agent_90_manual_step.sql",
          ),
          Copy(
            "91_schedule_times.sql",
            "20240301000129-dream_agent_91_schedule_times.sql",
          ),
          Copy(
            "92_mcp_inputs.sql",
            "20240301000130-dream_agent_92_mcp_inputs.sql",
          ),
          Copy(
            "93_sponsor_status.sql",
            "20240301000131-dream_agent_93_sponsor_status.sql",
          ),
          Copy(
            "94_mcp_tasks.sql",
            "20240301000132-dream_agent_94_mcp_tasks.sql",
          ),
          Copy(
            "95_script_notes.sql",
            "20240301000133-dream_agent_95_script_notes.sql",
          ),
          Copy(
            "96_run_memory.sql",
            "20240301000134-dream_agent_96_run_memory.sql",
          ),
          Copy(
            "97_procedure_publications.sql",
            "20240301000135-dream_agent_97_procedure_publications.sql",
          ),
          Copy(
            "98_workflow_migration.sql",
            "20240301000136-dream_agent_98_workflow_migration.sql",
          ),
          Copy(
            "99_content_copies.sql",
            "20240301000137-dream_agent_99_content_copies.sql",
          ),
        ]),
      )
      |> or_fail_with(
        "Expected the operation to ignore unrelated names and invalid dates",
      )
    }),
    it("report a future timestamp before any write", fn() {
      // Arrange
      let assert Ok(now) = parse_rfc3339("2024-02-29T23:59:59.800Z")
      let names = ["20240301000000-widgets.sql"]

      // Act
      let actual = planned(names, at: now)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "A migration is dated in the future",
          AgentError(
            None,
            None,
            CopyFailed(FutureMigration("20240301000000", "20240229235959")),
          ),
        )),
      )
      |> or_fail_with(
        "Expected the operation to report a future timestamp before any write",
      )
    }),
    it("avoid reusing the timestamp of a host migration", fn() {
      // Arrange
      let assert Ok(now) = parse_rfc3339("2024-02-29T23:59:59.800Z")
      let names = ["20240229235959-widgets.sql"]

      // Act
      let actual = planned(names, at: now)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Conflict(
          "The current migration timestamp is already in use",
          AgentError(None, None, CopyFailed(TimestampInUse("20240229235959"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to avoid reusing the timestamp of a host migration",
      )
    }),
    it("require a destination for the copy command", fn() {
      // Act
      let actual = run_command(["copy"])

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Usage: copy --to <migration folder>",
          AgentError(None, None, CopyFailed(InvalidCopyCommand)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to require a destination for the copy command",
      )
    }),
    it("reject an empty path before consulting the filesystem", fn() {
      // Act
      let actual = command_copy("")

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Invalid(
          "Usage: copy --to <migration folder>",
          AgentError(None, None, CopyFailed(InvalidCopyCommand)),
        )),
      )
      |> or_fail_with(
        "Expected the operation to reject an empty path before consulting the filesystem",
      )
    }),
    it("preserve a failed directory lookup", fn() {
      // Arrange
      let folder = "build/" <> to_string(v7())

      // Act
      let actual = copied(folder)

      // Assert
      actual
      |> should
      |> be_equal(
        Error(Failed(
          "Cannot read the application migration folder",
          AgentError(None, None, CopyFailed(FolderNotRead(folder, "enoent"))),
        )),
      )
      |> or_fail_with(
        "Expected the operation to preserve a failed directory lookup",
      )
    }),
    it("report no new files for an installed package", fn() {
      // Arrange
      let folder = "build/" <> to_string(v7())
      let assert Ok(Nil) =
        write(folder <> "/20240101000000-dream_agent_1_a.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000001-dream_agent_2_b.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000002-dream_agent_3_c.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000003-dream_agent_4_d.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000005-dream_agent_5_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000006-dream_agent_6_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000007-dream_agent_7_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000008-dream_agent_8_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000009-dream_agent_9_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000010-dream_agent_10_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000011-dream_agent_11_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000012-dream_agent_12_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000013-dream_agent_13_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000014-dream_agent_14_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000015-dream_agent_15_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000016-dream_agent_16_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000017-dream_agent_17_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000018-dream_agent_18_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000019-dream_agent_19_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000020-dream_agent_20_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000021-dream_agent_21_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000022-dream_agent_22_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000023-dream_agent_23_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000024-dream_agent_24_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000025-dream_agent_25_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000026-dream_agent_26_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000027-dream_agent_27_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000028-dream_agent_28_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000029-dream_agent_29_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000030-dream_agent_30_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000031-dream_agent_31_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000032-dream_agent_32_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000033-dream_agent_33_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000034-dream_agent_34_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000035-dream_agent_35_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000036-dream_agent_36_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000037-dream_agent_37_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000038-dream_agent_38_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000039-dream_agent_39_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000040-dream_agent_40_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000041-dream_agent_41_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000042-dream_agent_42_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000043-dream_agent_43_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000044-dream_agent_44_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000045-dream_agent_45_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000046-dream_agent_46_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000047-dream_agent_47_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000048-dream_agent_48_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000049-dream_agent_49_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000050-dream_agent_50_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000051-dream_agent_51_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000052-dream_agent_52_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000053-dream_agent_53_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000054-dream_agent_54_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000055-dream_agent_55_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000056-dream_agent_56_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000057-dream_agent_57_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000058-dream_agent_58_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000059-dream_agent_59_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000100-dream_agent_60_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000101-dream_agent_61_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000102-dream_agent_62_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000103-dream_agent_63_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000104-dream_agent_64_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000105-dream_agent_65_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000106-dream_agent_66_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000107-dream_agent_67_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000108-dream_agent_68_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000109-dream_agent_69_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000110-dream_agent_70_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000111-dream_agent_71_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000112-dream_agent_72_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000113-dream_agent_73_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000114-dream_agent_74_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000115-dream_agent_75_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000116-dream_agent_76_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000117-dream_agent_77_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000118-dream_agent_78_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000119-dream_agent_79_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000120-dream_agent_80_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000121-dream_agent_81_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000122-dream_agent_82_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000123-dream_agent_83_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000124-dream_agent_84_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000125-dream_agent_85_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000126-dream_agent_86_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000127-dream_agent_87_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000128-dream_agent_88_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000129-dream_agent_89_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000130-dream_agent_90_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000131-dream_agent_91_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000132-dream_agent_92_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000133-dream_agent_93_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000134-dream_agent_94_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000135-dream_agent_95_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000136-dream_agent_96_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000137-dream_agent_97_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000138-dream_agent_98_other.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000139-dream_agent_99_other.sql", "old")

      // Act
      let actual = command_copy(folder)

      // Assert
      actual
      |> should
      |> be_equal(Ok([]))
      |> or_fail_with(
        "Expected the operation to report no new files for an installed package",
      )
    }),
    it("preserve the exact SQL of a copied file", fn() {
      // Arrange
      let folder = "build/" <> to_string(v7())
      let assert Ok(Nil) =
        write(folder <> "/20240101000000-dream_agent_1_a.sql", "old")
      let assert Ok(Nil) =
        write(folder <> "/20240101000001-dream_agent_2_b.sql", "old")
      let assert Ok(expected) = read("priv/migrations/3_usage_audit_outbox.sql")
      let assert Ok([destination, ..]) = copied(folder)

      // Act
      let actual = read(destination)

      // Assert
      actual
      |> should
      |> be_equal(Ok(expected))
      |> or_fail_with(
        "Expected the operation to preserve the exact SQL of a copied file",
      )
    }),
    it("print exactly the names copied in package order", fn() {
      // Arrange
      let folder = "build/migration-case-" <> to_string(v7())
      let assert Ok(Nil) = write(folder <> "/.gitkeep", "")
      let config = new() |> arguments(["copy", "--to", folder])

      // Act
      let actual = run(config, main: run_cli, input: Normal)

      // Assert
      actual
      |> should
      |> be_equal(Ok(VmOutcome(Returned, 0, copied_paths(folder), "")))
      |> or_fail_with(
        "Expected the operation to print exactly the names copied in package order",
      )
    })
      |> with_cli_timeout,
    it("identify a missing package on the command line", fn() {
      // Arrange
      let folder = "build/migration-case-" <> to_string(v7())
      let assert Ok(Nil) = write(folder <> "/.gitkeep", "")
      let config = new() |> arguments(["copy", "--to", folder])

      // Act
      let actual = run(config, main: run_cli, input: MissingPackage)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(VmOutcome(Halted, 1, "", "Cannot locate the Dream Agent package\n")),
      )
      |> or_fail_with(
        "Expected the operation to identify a missing package on the command line",
      )
    })
      |> with_cli_timeout,
    it("identify an incomplete package on the command line", fn() {
      // Arrange
      let folder = "build/migration-case-" <> to_string(v7())
      let assert Ok(Nil) = write(folder <> "/.gitkeep", "")
      let config = new() |> arguments(["copy", "--to", folder])

      // Act
      let actual = run(config, main: run_cli, input: MissingSource(folder))

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(VmOutcome(Halted, 1, "", "Cannot read a packaged migration\n")),
      )
      |> or_fail_with(
        "Expected the operation to identify an incomplete package on the command line",
      )
    })
      |> with_cli_timeout,
    it("reject a future migration without printing new paths", fn() {
      // Arrange
      let folder = "build/migration-case-" <> to_string(v7())
      let assert Ok(Nil) = write(folder <> "/.gitkeep", "")
      let config = new() |> arguments(["copy", "--to", folder])
      let assert Ok(Nil) =
        write(folder <> "/20990101000000-host.sql", "existing")

      // Act
      let actual = run(config, main: run_cli, input: Normal)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(VmOutcome(Halted, 1, "", "A migration is dated in the future\n")),
      )
      |> or_fail_with(
        "Expected the operation to reject a future migration without printing new paths",
      )
    })
      |> with_cli_timeout,
    it("report a failed destination write", fn() {
      // Arrange
      let folder = "build/migration-case-" <> to_string(v7())
      let assert Ok(Nil) = write(folder <> "/.gitkeep", "")
      let config = new() |> arguments(["copy", "--to", folder])
      make_read_only(folder)

      // Act
      let actual = run(config, main: run_cli, input: Normal)
      restore_access(folder)

      // Assert
      actual
      |> should
      |> be_equal(
        Ok(VmOutcome(Halted, 1, "", "Cannot create the application migration\n")),
      )
      |> or_fail_with(
        "Expected the operation to report a failed destination write",
      )
    })
      |> with_cli_timeout,
  ])
}

// Dream Test starts the outer clock before preparing child coverage.
// Keep the VM's own 30-second deadline and allow time for setup and reporting.
fn with_cli_timeout(node: UnitNode) -> UnitNode {
  let assert Test(..) = node
  Test(..node, timeout_ms: Some(60_000))
}

@external(erlang, "dream_agent_migration_fixture", "prepare_package")
fn prepare_package(scenario: Scenario) -> Nil

@external(erlang, "dream_agent_migration_fixture", "make_read_only")
fn make_read_only(folder: String) -> Nil

@external(erlang, "dream_agent_migration_fixture", "restore_access")
fn restore_access(folder: String) -> Nil

@external(erlang, "dream_agent_migration_fixture", "copied_paths")
fn copied_paths(folder: String) -> String
