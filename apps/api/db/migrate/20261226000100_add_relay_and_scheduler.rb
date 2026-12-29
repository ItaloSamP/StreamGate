class AddRelayAndScheduler < ActiveRecord::Migration[8.1]
  def change
    change_table :jobs, bulk: true do |t|
      # Attempt of the current command: a late notice of an older one is ignored.
      t.integer :attempt, default: 1, null: false
      t.datetime :next_attempt_at
      t.datetime :stage_started_at
      # The stage that stage_started_at refers to: the worker changes the status without clearing it.
      t.string :stage_started_stage
    end
    add_index :jobs, :next_attempt_at, where: "next_attempt_at IS NOT NULL"

    create_table :scheduled_runs, id: false do |t|
      t.string :task, null: false, primary_key: true
      t.integer :interval_seconds, null: false
      t.datetime :last_started_at
      t.datetime :last_finished_at
      t.text :last_error
      t.datetime :next_run_at, null: false
    end

    create_table :inbox_messages, id: false do |t|
      t.string :message_id, null: false, primary_key: true
      t.string :message_type, null: false
      t.datetime :processed_at, default: -> { "CURRENT_TIMESTAMP" }, null: false
    end
  end
end
