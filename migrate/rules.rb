require 'json'
require_relative '../core/lib/files'
require_relative '../core/lib/evidence'

module UG
  module Transfer
    FORMAT = 1
    HOLD = 30 * 86_400
    GROUPS = %w[identity installation files clients workflows].freeze
    CATEGORIES = %w[data jobs customizations].freeze
    ITEM_FIELDS = %w[name group owner source destination bytes sha256 mode consumers method verification rollback].freeze
    EXCLUSION_FIELDS = (ITEM_FIELDS + %w[reason replacement replacement_verified]).freeze
    OLD_EVIDENCE_FIELDS = %w[observed items census_complete consistent_copy originals_intact separate_logins
                             single_writer backup restore old_account handovers inactive_since switch_complete
                             independent_operation unresolved_failures approval rehearsal].freeze
    VERIFY_FIELDS = %w[manifest_sha256 backup restore old_account handovers inactive_since switch_complete
                       independent_operation unresolved_failures approval rehearsal].freeze
    SCAN_FIELDS = %w[category name kind bytes sha256 mode uid gid target].freeze
    MANIFEST_FIELDS = %w[format program command ok state complete categories items summary inactive_since
                         hold_until hold_active preserve manifest_sha256].freeze
    BACKUP_FIELDS = %w[sha256 verified_at independent encrypted protected source_volume same_volume].freeze
    RESTORE_FIELDS = %w[sha256 accepted_at fresh_root original_absent launches_disabled reauthorization_required
                        stores_reopened metadata_matches workflow_passed free_bytes required_bytes target_owner
                        reauthorization credential_references credential_values_copied session_copied old_account_preserved
                        newer_work target_volume].freeze
    REAUTH_FIELDS = %w[credential_references credential_values_copied session_copied old_account_preserved].freeze
    NEWER_WORK_FIELDS = %w[present preserved_separately merged].freeze
    APPROVAL_FIELDS = %w[action account sha256 approved_at].freeze
    ARCHIVE_META = '.ug-compact-meta.json'
    MAX_JSON = 8 * 1024 * 1024
    READ_CHUNK = 65_536

    def self.fail!(code, id, text, action = nil)
      raise UG::Error.new(code, id, text, action)
    end

    def self.text?(value)
      value.is_a?(String) && !value.strip.empty?
    end

    def self.names?(list)
      list.is_a?(Array) && !list.empty? && list.all? { |v| text?(v) }
    end

    def self.unique_references?(list)
      list.uniq.size == list.size
    end

    def self.bytes?(value)
      value.is_a?(Integer) && value >= 0
    end

    def self.digest?(value)
      text?(value) && value.match?(/\A[0-9a-f]{64}\z/)
    end

    def self.time?(value, now)
      value.is_a?(Integer) && value.between?(1, now)
    end

    def self.only_fields(record, allowed)
      fail!(76, 'unexpected_field', 'unexpected evidence field') unless (record.keys - allowed).empty?
    end

    def self.flags?(record, *keys)
      keys.all? { |key| record[key] == true }
    end

    def self.check_inventory(data)
      fail!(76, 'incomplete_census', 'incomplete census') unless data.is_a?(Hash)
      only_fields(data, OLD_EVIDENCE_FIELDS)
      observed = data['observed']
      items = data['items']
      fail!(76, 'incomplete_census', 'incomplete census') unless data['census_complete'] == true && names?(observed) &&
        observed.uniq.size == observed.size && items.is_a?(Array) && items.all? { |i| i.is_a?(Hash) }
      listed = items.map { |i| i['name'] }
      fail!(76, 'unlisted_item', 'unlisted item') unless names?(listed) && listed.sort == observed.sort
      fail!(76, 'incomplete_groups', 'incomplete inventory groups') unless (GROUPS - items.map { |i| i['group'] }).empty?
      items.each do |item|
        fields = %w[owner source destination verification rollback]
        fail!(76, 'incomplete_item', 'incomplete item') unless fields.all? { |key| text?(item[key]) } &&
          GROUPS.include?(item['group']) && bytes?(item['bytes']) && digest?(item['sha256']) &&
          text?(item['mode']) && item['mode'].match?(/\A0[0-7]{3}\z/) && names?(item['consumers'])
        case item['method']
        when 'exclude'
          only_fields(item, EXCLUSION_FIELDS)
          fail!(76, 'exclusion', 'exclusion not proven') unless text?(item['reason']) && text?(item['replacement']) && item['replacement_verified'] == true
        when 'copy', 'recreate'
          only_fields(item, ITEM_FIELDS)
          fail!(76, 'same_destination', 'same destination') if item['source'] == item['destination']
        else
          fail!(76, 'unknown_method', 'unknown transfer method')
        end
      end
      fail!(76, 'unsafe_transfer', 'unsafe transfer') unless flags?(data, 'consistent_copy', 'originals_intact', 'separate_logins', 'single_writer')
    end

    def self.check_restore(data, now)
      backup = data['backup']
      drill = data['restore']
      fail!(76, 'unverified_backup', 'unverified backup') unless backup.is_a?(Hash) && digest?(backup['sha256']) &&
        time?(backup['verified_at'], now) && flags?(backup, 'encrypted', 'protected')
      only_fields(backup, BACKUP_FIELDS)
      if backup.key?('same_volume') && ![true, false].include?(backup['same_volume'])
        fail!(76, 'unverified_backup', 'unverified backup')
      end
      if backup.key?('source_volume') && !text?(backup['source_volume'])
        fail!(76, 'unverified_backup', 'unverified backup')
      end
      fail!(76, 'not_independent', 'not independent') if backup['same_volume'] == true
      fail!(76, 'not_independent', 'not independent') unless backup['independent'] == true
      fail!(76, 'restore_not_accepted', 'restore not accepted') unless drill.is_a?(Hash) && drill['sha256'] == backup['sha256'] &&
        time?(drill['accepted_at'], now) && drill['accepted_at'] >= backup['verified_at']
      only_fields(drill, RESTORE_FIELDS)
      if drill.key?('target_volume') && !text?(drill['target_volume'])
        fail!(76, 'unverified_backup', 'unverified backup')
      end
      if backup['source_volume'] && drill['target_volume'] && backup['source_volume'] == drill['target_volume']
        fail!(76, 'not_independent', 'not independent')
      end
      if drill.key?('target_owner')
        fail!(77, 'metadata_mismatch', 'metadata mismatch') unless drill['target_owner'].is_a?(String) &&
          drill['target_owner'].match?(/\A[0-9]+:[0-9]+\z/)
      end
      fail!(76, 'not_independent', 'not independent') unless flags?(drill, 'fresh_root', 'original_absent')
      fail!(76, 'unsafe_restore', 'unsafe restore') unless flags?(drill, 'launches_disabled', 'reauthorization_required', 'stores_reopened')
      direct_reauth = %w[credential_references credential_values_copied session_copied old_account_preserved].any? { |key| drill.key?(key) }
      if drill.key?('reauthorization')
        fail!(76, 'unsafe_restore', 'unsafe restore') if direct_reauth
        reauth = drill['reauthorization']
        fail!(76, 'unsafe_restore', 'unsafe restore') unless reauth.is_a?(Hash)
        only_fields(reauth, REAUTH_FIELDS)
        fail!(76, 'unsafe_restore', 'unsafe restore') unless names?(reauth['credential_references']) &&
          reauth['credential_values_copied'] == false && reauth['session_copied'] == false &&
          reauth['old_account_preserved'] == true
        fail!(77, 'metadata_mismatch', 'metadata mismatch', 'use a separate credential reference for each account') unless unique_references?(reauth['credential_references'])
      elsif direct_reauth
        fail!(76, 'unsafe_restore', 'unsafe restore') unless names?(drill['credential_references']) &&
          drill['credential_values_copied'] == false && drill['session_copied'] == false &&
          drill['old_account_preserved'] == true
        fail!(77, 'metadata_mismatch', 'metadata mismatch', 'use a separate credential reference for each account') unless unique_references?(drill['credential_references'])
      end
      if drill.key?('newer_work')
        newer = drill['newer_work']
        fail!(76, 'newer_work', 'newer work', 'copy newer work separately before return') unless newer.is_a?(Hash)
        only_fields(newer, NEWER_WORK_FIELDS)
        if newer.key?('present') && ![true, false].include?(newer['present'])
          fail!(76, 'newer_work', 'newer work', 'copy newer work separately before return')
        end
        present = newer.key?('present') ? newer['present'] : true
        if present && newer['preserved_separately'] != true
          fail!(76, 'newer_work', 'newer work', 'copy newer work separately before return')
        end
        fail!(76, 'unsafe_restore', 'unsafe restore') if newer['merged'] == true
      end
      fail!(76, 'free_space', 'free space') unless bytes?(drill['free_bytes']) && bytes?(drill['required_bytes']) &&
        drill['required_bytes'] > 0 && drill['free_bytes'] >= drill['required_bytes']
      fail!(77, 'metadata_mismatch', 'metadata mismatch') unless drill['metadata_matches'] == true
      fail!(1, 'workflow_failed', 'workflow failed') unless drill['workflow_passed'] == true
    end

    def self.approval_valid?(approval, data, review_at, now)
      approval.is_a?(Hash) && (approval.keys - APPROVAL_FIELDS).empty? &&
        approval['action'] == 'remove' && approval['account'] == data['old_account'] &&
        approval['sha256'] == data['backup']['sha256'] && time?(approval['approved_at'], now) &&
        approval['approved_at'] >= review_at && approval['approved_at'] >= data['restore']['accepted_at']
    end

    def self.check_retire(data, now)
      handovers = data['handovers']
      inactive = data['inactive_since']
      fail!(76, 'incomplete_switch', 'incomplete switch') unless flags?(data, 'switch_complete', 'independent_operation') &&
        text?(data['old_account']) && time?(inactive, now) && handovers.is_a?(Array) &&
        !handovers.empty? && handovers.all? { |t| time?(t, now) }
      if data['rehearsal'] == true
        fail!(76, 'incomplete_switch', 'isolated rehearsal is not a real switch', 'run the real switch before retirement')
      end
      fail!(76, 'unresolved_failure', 'unresolved failure') unless data['unresolved_failures'] == []
      old = data['old_account']
      if text?(old) && data['items'].is_a?(Array)
        data['items'].each do |item|
          next unless item.is_a?(Hash)
          values = [item['name'], item['owner'], item['source'], item['destination'], item['verification'], item['rollback'], item['reason'], item['replacement']]
          values.concat(item['consumers']) if item['consumers'].is_a?(Array)
          hit = values.any? { |value| value.is_a?(String) && value.include?(old) }
          fail!(76, 'old_dependency', 'old dependency', 'remove the old path, user and launch label references before retirement') if hit
        end
      end
      last = handovers.max
      review = [last, inactive].max + HOLD
      fail!(76, 'hold', '30-day hold') if now < review
      backup = data['backup']
      fail!(76, 'backup_predates_switch', 'backup predates switch') if backup['verified_at'] < last
      approval = data['approval']
      fail!(2, 'owner_approval', 'explicit owner approval', 'obtain explicit owner approval for remove') unless approval.is_a?(Hash)
      fail!(76, 'owner_approval', 'owner approval') unless approval['action'] == 'remove' &&
        approval['account'] == data['old_account'] && approval['sha256'] == backup['sha256'] &&
        time?(approval['approved_at'], now) && approval['approved_at'] >= review &&
        approval['approved_at'] >= data['restore']['accepted_at']
      only_fields(approval, APPROVAL_FIELDS)
    end
  end
end
