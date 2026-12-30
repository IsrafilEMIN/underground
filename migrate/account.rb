require 'digest'
require 'json'
require 'rubygems/package'
require 'zlib'
require_relative 'rules'
require_relative '../core/lib/snapshot'
require_relative '../core/lib/result'

module UG
  module Transfer
    def self.category_roots(root)
      CATEGORIES.each_with_object({}) { |category, roots| roots[category] = File.join(root, category) }
    end

    def self.format_mode(st)
      format('%04o', st.mode & 0o7777)
    end

    def self.result(command, fields)
      { 'format' => FORMAT, 'program' => 'ug-inventory', 'command' => command,
        'ok' => true, 'state' => 'ok' }.merge(fields)
    end

    def self.file_bytes(items)
      items.select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
    end

    def self.item_counts(items)
      { 'items' => items.length, 'files' => items.count { |i| i['kind'] == 'file' },
        'dirs' => items.count { |i| i['kind'] == 'dir' },
        'symlinks' => items.count { |i| i['kind'] == 'symlink' },
        'bytes' => file_bytes(items) }
    end

    def self.category_meta_for(root)
      CATEGORIES.each_with_object({}) do |category, meta|
        st = File.lstat(File.join(root, category)) rescue restore_source_changed!
        restore_source_changed! unless st.directory? && !st.symlink?
        meta[category] = { 'mode' => format_mode(st), 'uid' => st.uid, 'gid' => st.gid }
      end
    end

    def self.require_free_space!(target, free_bytes, required)
      free = free_bytes.nil? ? available_bytes(File.dirname(target)) : free_bytes
      fail!(76, 'free_space', 'free space', 'free space or choose another target') if free < required
      free
    end

    def self.create_category_dirs!(stage)
      CATEGORIES.each do |category|
        begin
          Dir.mkdir(File.join(stage, category), 0o700)
        rescue SystemCallError
          restore_target_inaccessible!
        end
      end
    end

    def self.create_item_dirs!(stage, items, source: nil)
      items.select { |item| item['kind'] == 'dir' }
           .sort_by { |item| [item['name'].count('/'), item['category'], item['name']] }
           .each do |item|
        if source
          st = File.lstat(File.join(source, item['category'], item['name'])) rescue restore_source_changed!
          unless st.directory? && !st.symlink? && st.uid == item['uid'] && st.gid == item['gid'] &&
                 format_mode(st) == item['mode']
            restore_source_changed!
          end
        end
        begin
          Dir.mkdir(File.join(stage, item['category'], item['name']), 0o700)
        rescue SystemCallError
          restore_target_inaccessible!
        end
      end
    end

    def self.write_category_tree!(stage, source, items, category_meta, target_owner: nil)
      create_category_dirs!(stage)
      create_item_dirs!(stage, items, source: source)
      items.each do |item|
        next if item['kind'] == 'dir'
        src = File.join(source, item['category'], item['name'])
        dst = File.join(stage, item['category'], item['name'])
        if item['kind'] == 'file'
          restore_file_item!(item, src, dst)
        else
          restore_symlink_item!(item, src, dst)
        end
      end
      UG::Snapshot.apply_tree_metadata(stage, metadata_entries(items, category_meta),
                                       owner: target_owner, error: method(:metadata_error!))
    end

    def self.scan_category(category, root)
      errors = {
        incomplete: [76, 'incomplete', 'incomplete inventory', 'check every inventory location and scan again'],
        unreadable: [76, 'incomplete', 'inventory location is not accessible',
                     'check every inventory location and scan again'],
        changed: [76, 'incomplete', 'item changed while reading', 'stop writers and scan again'],
        unsafe: [77, 'unsafe', 'inventory holds an unsupported item type',
                 'remove or replace the special file, then scan again'],
        text: [77, 'unsafe', 'inventory is not valid text', 'check the item and scan again']
      }
      error = lambda do |reason, detail, _path|
        code, id, text, action = errors[reason]
        text = "inventory #{detail} is not valid text" if reason == :text
        fail!(code, id, text, action)
      end
      UG::Snapshot.scan_tree(category, root, error: error)
    rescue UG::Error
      raise
    rescue SystemCallError
      fail!(76, 'incomplete', 'inventory location is not accessible', 'check every inventory location and scan again')
    end

    def self.publish_error!(reason, _path = nil, _st = nil)
      if reason == :exists
        fail!(76, 'target_exists', 'restore target already exists', 'choose a new isolated target and retry')
      else
        restore_target_inaccessible!
      end
    end

    def self.metadata_error!(_reason, _path = nil, _st = nil)
      restore_metadata_failed!
    end

    def self.metadata_entries(items, category_meta)
      entries = category_meta.map do |category, meta|
        { 'path' => category, 'kind' => 'dir', 'mode' => meta['mode'], 'uid' => meta['uid'], 'gid' => meta['gid'] }
      end
      entries + items.map { |item| item.merge('path' => "#{item['category']}/#{item['name']}") }
    end

    def self.plain_name?(name)
      return false unless name.is_a?(String) && !name.empty?
      return false if name.start_with?('/') || name.match?(/[\x00-\x1f\x7f]/)
      parts = name.split('/', -1)
      parts.none? { |part| part.empty? || part == '.' || part == '..' }
    end

    def self.canonical_item(item)
      kind = item['kind']
      out = {
        'category' => item['category'], 'name' => item['name'], 'kind' => kind,
        'bytes' => item['bytes'], 'sha256' => item['sha256'], 'mode' => item['mode'],
        'uid' => item['uid'], 'gid' => item['gid']
      }
      out['target'] = item['target'] if kind == 'symlink'
      out
    end

    def self.validate_item!(item)
      bad = -> { fail!(77, 'metadata_mismatch', 'manifest item is not valid', 'scan the inventory again') }
      bad.call unless item.is_a?(Hash)
      kind = item['kind']
      valid = (item.keys - SCAN_FIELDS).empty? &&
        %w[category name kind bytes sha256 mode uid gid].all? { |key| item.key?(key) } &&
        CATEGORIES.include?(item['category']) && text?(item['name']) && plain_name?(item['name']) &&
        %w[file dir symlink].include?(kind) && bytes?(item['bytes']) && digest?(item['sha256']) &&
        item['mode'].is_a?(String) && item['mode'].match?(/\A[0-7]{4}\z/) &&
        item['uid'].is_a?(Integer) && item['uid'] >= 0 &&
        item['gid'].is_a?(Integer) && item['gid'] >= 0 &&
        (kind == 'symlink' ? item['target'].is_a?(String) && !item['target'].empty? : !item.key?('target'))
      bad.call unless valid
      item
    end

    def self.summary_for(items)
      categories = CATEGORIES.each_with_object({}) do |category, out|
        out[category] = item_counts(items.select { |i| i['category'] == category })
      end
      item_counts(items).merge('categories' => categories)
    end

    def self.manifest_digest(items, inactive_since)
      payload = {
        'format' => FORMAT, 'categories' => CATEGORIES,
        'items' => items, 'inactive_since' => inactive_since
      }
      Digest::SHA256.hexdigest(JSON.generate(payload))
    end

    def self.check_scan_roots!(roots)
      expanded = CATEGORIES.map do |category|
        root = roots.fetch(category)
        fail!(76, 'incomplete', 'incomplete inventory', 'check every inventory location and scan again') unless text?(root)
        File.expand_path(root)
      end
      if expanded.each_with_index.all? { |path, index| File.basename(path) == CATEGORIES[index] } &&
         expanded.all? { |path| File.dirname(path) == File.dirname(expanded.first) }
        st = File.lstat(File.dirname(expanded.first)) rescue nil
        unless st && st.directory? && !st.symlink?
          fail!(76, 'incomplete', 'incomplete inventory', 'check every inventory location and scan again')
        end
      end
    end

    def self.collect_items(roots)
      check_scan_roots!(roots)
      CATEGORIES.flat_map { |category| scan_category(category, roots.fetch(category)) }
                 .map { |item| canonical_item(item) }
                 .sort_by { |item| [CATEGORIES.index(item['category']), item['name']] }
    end

    def self.build_manifest(roots, inactive_since: nil, now: Time.now.to_i)
      valid_inactive = inactive_since.nil? ||
                       (inactive_since.is_a?(Integer) && inactive_since.between?(1, now))
      unless valid_inactive
        fail!(64, 'usage', '--inactive-since needs a past Unix time', 'call it as the message shows')
      end
      items = collect_items(roots)
      hold_until = inactive_since ? inactive_since + HOLD : nil
      hold_active = hold_until ? now < hold_until : nil
      result('scan', {
        'complete' => true, 'categories' => CATEGORIES, 'items' => items,
        'summary' => summary_for(items), 'inactive_since' => inactive_since,
        'hold_until' => hold_until, 'hold_active' => hold_active, 'preserve' => true,
        'manifest_sha256' => manifest_digest(items, inactive_since)
      })
    end

    def self.read_json_text(path, id, text, action)
      fail!(76, id, text, action) unless path.is_a?(String) && !path.empty?
      st = File.lstat(path) rescue nil
      fail!(76, id, text, action) unless st && st.file? && !st.symlink? && st.size <= MAX_JSON
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
          data = file.read(MAX_JSON + 1)
          after = file.stat
          fail!(76, id, text, action) unless after.dev == st.dev && after.ino == st.ino && after.size == st.size
          data
        end
      rescue SystemCallError
        fail!(76, id, text, action)
      end
      fail!(76, id, text, action) unless raw && raw.bytesize <= MAX_JSON
      raw = raw.force_encoding(Encoding::UTF_8)
      fail!(76, id, text, action) unless raw.valid_encoding?
      raw
    end

    def self.parse_document(raw, id, text, action)
      Files.strict_json(raw)
    rescue JSON::ParserError
      fail!(76, id, text, action)
    end

    def self.parse_manifest(raw)
      fail!(76, 'manifest', 'manifest is missing or not valid', 'run ug-inventory scan first') if raw.nil?
      doc = parse_document(raw, 'manifest', 'manifest is missing or not valid', 'run ug-inventory scan first')
      fail!(77, 'metadata_mismatch', 'manifest is not valid', 'scan the inventory again') unless doc.is_a?(Hash)
      valid = doc.keys.sort == MANIFEST_FIELDS.sort && doc['format'] == FORMAT &&
        doc['program'] == 'ug-inventory' && doc['command'] == 'scan' && doc['ok'] == true &&
        doc['state'] == 'ok' && doc['complete'] == true && doc['categories'] == CATEGORIES &&
        doc['items'].is_a?(Array) && doc['preserve'] == true && digest?(doc['manifest_sha256']) &&
        (doc['inactive_since'].nil? || (doc['inactive_since'].is_a?(Integer) && doc['inactive_since'] >= 1)) &&
        (doc['inactive_since'] ? (doc['hold_until'] == doc['inactive_since'] + HOLD &&
                                  [true, false].include?(doc['hold_active'])) :
                                 (doc['hold_until'].nil? && doc['hold_active'].nil?))
      fail!(77, 'metadata_mismatch', 'manifest is not valid', 'scan the inventory again') unless valid
      items = doc['items'].map { |item| canonical_item(validate_item!(item)) }
      unless manifest_digest(items, doc['inactive_since']) == doc['manifest_sha256']
        fail!(77, 'metadata_mismatch', 'manifest digest does not match', 'scan a complete inventory again')
      end
      unless doc['summary'] == summary_for(items)
        fail!(77, 'metadata_mismatch', 'manifest summary does not match', 'scan a complete inventory again')
      end
      doc.merge('items' => items)
    end

    def self.journal_item?(item)
      return false unless item['kind'] == 'file'
      base = File.basename(item['name'])
      base == 'journal.jsonl' || base.end_with?('.journal.jsonl')
    end

    def self.check_journal!(path)
      torn = false
      File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
        file.binmode
        file.each_line("\n".b) do |line|
          unless line.end_with?("\n".b)
            torn = true
            break
          end
          text = line.byteslice(0, line.bytesize - 1)
          text = text.byteslice(0, text.bytesize - 1) if text.end_with?("\r".b)
          text = text.force_encoding(Encoding::UTF_8)
          if !text.valid_encoding? || text.empty?
            torn = true
            break
          end
          begin
            JSON.parse(text)
          rescue JSON::ParserError
            torn = true
            break
          end
        end
      end
      fail!(1, 'torn_journal', 'torn journal', 'recopy at a consistent boundary') if torn
    rescue Error
      raise
    rescue SystemCallError
      fail!(76, 'incomplete', 'restore location is not accessible', 'check the isolated restore and retry')
    end

    def self.check_journals!(roots, items)
      items.each do |item|
        next unless journal_item?(item)
        check_journal!(File.join(roots.fetch(item['category']), item['name']))
      end
    end

    def self.verify_tree(manifest, roots, target_owner: nil)
      expected = manifest['items']
      actual = collect_items(roots)
      check_journals!(roots, actual)
      expected_map = items_by_key(expected)
      actual_map = items_by_key(actual)
      unless expected_map.keys.sort == actual_map.keys.sort
        fail!(77, 'metadata_mismatch', 'restored content does not match the manifest',
              'restore the exact final backup again')
      end
      expected_map.keys.sort.each do |key|
        want = expected_map[key]
        got = actual_map[key]
        target_ok = want['kind'] == 'symlink' ? got['kind'] == 'symlink' && got['target'] == want['target'] :
                                                !got.key?('target')
        owner_ok = if target_owner
                     uid, gid = target_owner.split(':', 2)
                     got['uid'].to_s == uid && got['gid'].to_s == gid
                   else
                     got['uid'] == want['uid'] && got['gid'] == want['gid']
                   end
        match = got['kind'] == want['kind'] && got['bytes'] == want['bytes'] &&
                got['sha256'] == want['sha256'] && got['mode'] == want['mode'] &&
                target_ok && owner_ok
        unless match
          fail!(77, 'metadata_mismatch', 'restored content does not match the manifest',
                'restore the exact final backup again')
        end
      end
      true
    rescue Error
      raise
    rescue SystemCallError
      fail!(76, 'incomplete', 'restore location is not accessible', 'check the isolated restore and retry')
    end

    def self.validate_restore_evidence(manifest, evidence, now)
      unless evidence.is_a?(Hash)
        fail!(76, 'restore_not_accepted', 'restore not accepted',
              'supply restore evidence for this manifest')
      end
      only_fields(evidence, VERIFY_FIELDS)
      check_restore(evidence, now)
      unless evidence['manifest_sha256'] == manifest['manifest_sha256']
        fail!(76, 'restore_not_accepted', 'restore not accepted',
              'verify the exact final backup and manifest')
      end
      if manifest['inactive_since'] && evidence['inactive_since'] != manifest['inactive_since']
        fail!(77, 'metadata_mismatch', 'metadata mismatch',
              'use the inventory inactive time and verify again')
      end
      true
    end

    def self.verify_restore(manifest, roots, evidence, now)
      validate_restore_evidence(manifest, evidence, now)
      target_owner = evidence['restore']['target_owner']
      verify_tree(manifest, roots, target_owner: target_owner)
      total = manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
      if evidence['restore']['required_bytes'] < total
        fail!(76, 'free_space', 'free space', 'measure enough space for the restored content')
      end
      true
    end

    def self.reauthorization_result_fields(evidence)
      drill = evidence['restore']
      reauth = drill['reauthorization']
      unless reauth
        fields = %w[credential_references credential_values_copied session_copied old_account_preserved]
        return {} unless fields.any? { |key| drill.key?(key) }
        reauth = drill
      end
      { 'reauthorization_required' => true, 'credential_references' => reauth['credential_references'].length,
        'credential_values_copied' => false, 'session_copied' => false, 'old_account_preserved' => true }
    end

    def self.verify_result(manifest, evidence)
      result('verify', {
        'restore_accepted' => true, 'manifest_sha256' => manifest['manifest_sha256'],
        'backup_sha256' => evidence['backup']['sha256'], 'items' => manifest['items'].length,
        'bytes' => file_bytes(manifest['items']), 'inactive_since' => manifest['inactive_since'],
        'hold_until' => manifest['hold_until'], 'hold_active' => manifest['hold_active'],
        'preserve' => true
      }).merge(reauthorization_result_fields(evidence))
    end

    def self.old_reference?(text, old_account)
      return false unless text?(text) && text?(old_account)
      marker = Regexp.new("(?<![A-Za-z0-9_])#{Regexp.escape(old_account)}(?![A-Za-z0-9_])")
      marker.match?(text) || /com\.(?:old|underground)\.[A-Za-z0-9._-]+/.match?(text)
    end

    def self.contains_old_dependency?(path, name, old_account)
      carry = ''.b
      File.open(path, 'rb') do |file|
        loop do
          chunk = file.read(READ_CHUNK)
          break unless chunk
          window = carry + chunk
          text = window.dup.force_encoding(Encoding::UTF_8)
          text = text.scrub('') unless text.valid_encoding?
          return true if old_reference?(text, old_account)
          if name.end_with?('.plist')
            text.scan(%r{<key>\s*Label\s*</key>\s*<string>([^<]+)</string>}) do |match|
              return true unless match[0].strip.start_with?('underground.svc.')
            end
          end
          keep = [4096, window.bytesize].min
          carry = window.byteslice(window.bytesize - keep, keep) || ''.b
        end
      end
      false
    rescue SystemCallError
      restore_target_inaccessible!
    end

    def self.check_old_dependencies!(manifest, roots, old_account)
      return unless text?(old_account)
      manifest['items'].each do |item|
        if old_reference?(item['name'], old_account) ||
           (item['kind'] == 'symlink' && old_reference?(item['target'], old_account))
          fail!(76, 'old_dependency', 'old dependency',
                'remove the old path, user and launch label references before retirement')
        end
        next unless item['kind'] == 'file'
        path = File.join(roots.fetch(item['category']), item['name'])
        next unless contains_old_dependency?(path, item['name'], old_account)
        fail!(76, 'old_dependency', 'old dependency', 'remove the old path, user and launch label references before retirement')
      end
    end

    def self.retire_result(manifest, roots, evidence, now)
      verify_restore(manifest, roots, evidence, now)
      check_retire(evidence, now)
      check_old_dependencies!(manifest, roots, evidence['old_account'])
      review = [evidence['handovers'].max, evidence['inactive_since']].max + HOLD
      result('retire', {
        'state' => 'review', 'owner_review' => true, 'remove' => false, 'restore_accepted' => true,
        'preserve' => true, 'manifest_sha256' => manifest['manifest_sha256'],
        'backup_sha256' => evidence['backup']['sha256'], 'items' => manifest['items'].length,
        'bytes' => file_bytes(manifest['items']), 'inactive_since' => evidence['inactive_since'],
        'hold_until' => review, 'hold_active' => false
      }).merge(reauthorization_result_fields(evidence))
    end

    def self.tree_items(root)
      scan_category('data', File.expand_path(root))
    end

    def self.tree_blocks(items)
      blocks = {}
      logical = 0
      items.each do |item|
        next unless %w[file symlink].include?(item['kind'])
        logical += item['bytes']
        key = if item['dev'] && item['ino']
                [:inode, item['dev'], item['ino']]
              else
                [:content, item['sha256'], item['bytes']]
              end
        blocks[key] = item['bytes'] unless blocks.key?(key)
      end
      [blocks, logical]
    end

    def self.space_stats_items(old_items, snapshot_items)
      old_blocks, old_logical = tree_blocks(old_items)
      snapshot_blocks, snapshot_logical = tree_blocks(snapshot_items)
      shared_keys = old_blocks.keys & snapshot_blocks.keys
      old_only_keys = old_blocks.keys - snapshot_blocks.keys
      snapshot_only_keys = snapshot_blocks.keys - old_blocks.keys
      shared = shared_keys.sum { |key| old_blocks[key] }
      old_only = old_only_keys.sum { |key| old_blocks[key] }
      snapshot_only = snapshot_only_keys.sum { |key| snapshot_blocks[key] }
      { 'old_logical_bytes' => old_logical, 'snapshot_logical_bytes' => snapshot_logical,
        'logical_bytes' => old_logical + snapshot_logical, 'shared_bytes' => shared,
        'old_only_bytes' => old_only, 'snapshot_only_bytes' => snapshot_only,
        'additional_bytes' => snapshot_only, 'recoverable_bytes' => old_only,
        'combined_bytes' => shared + old_only + snapshot_only,
        'old_blocks' => old_blocks.length, 'snapshot_blocks' => snapshot_blocks.length,
        'shared_blocks' => shared_keys.length }
    end

    def self.space_report(old_root, snapshot_root)
      stats = space_stats_items(tree_items(old_root), tree_items(snapshot_root))
      result('space', { 'counted_once' => true, 'preserve' => true, 'remove' => false }).merge(stats)
    end

    def self.ensure_parent_plain!(target)
      parent_st = File.lstat(File.dirname(target)) rescue nil
      restore_target_inaccessible! unless parent_st && parent_st.directory? && !parent_st.symlink?
    end

    def self.available_bytes(path)
      free = Files.available_bytes(path)
      fail!(76, 'free_space', 'free space', 'free space or choose another target') unless free
      free
    end

    def self.copy_tree_items!(items, source_root, stage_root)
      items.select { |item| item['kind'] == 'dir' }
           .sort_by { |item| [item['name'].count('/'), item['name']] }
           .each { |item| Dir.mkdir(File.join(stage_root, item['name']), 0o700) rescue restore_target_inaccessible! }
      items.each do |item|
        next if item['kind'] == 'dir'
        source = File.join(source_root, item['name'])
        target = File.join(stage_root, item['name'])
        item['kind'] == 'file' ? restore_file_item!(item, source, target) :
                                 restore_symlink_item!(item, source, target)
      end
    end

    def self.snapshot_result(stats, files, free_bytes)
      result('snapshot', {
        'snapshot_created' => true, 'target_verified' => true, 'previous_preserved' => true,
        'preserve' => true, 'remove' => false, 'files' => files,
        'bytes' => stats['snapshot_logical_bytes'], 'logical_bytes' => stats['snapshot_logical_bytes'],
        'shared_bytes' => stats['shared_bytes'], 'additional_bytes' => stats['additional_bytes'],
        'free_bytes' => free_bytes, 'combined_bytes' => stats['combined_bytes']
      })
    end

    def self.snapshot(source_root, previous_root, target_root, free_bytes, _now)
      source = File.expand_path(source_root)
      previous = File.expand_path(previous_root)
      target = File.expand_path(target_root)
      source_items = tree_items(source)
      stats = space_stats_items(tree_items(previous), source_items)
      UG::Snapshot.ensure_target_absent!(target, error: method(:publish_error!))
      ensure_parent_plain!(target)
      if Paths.overlap?(target, source) || Paths.overlap?(target, previous)
        fail!(76, 'unsafe_restore', 'restore target overlaps the source',
              'choose a separate isolated target')
      end
      free = require_free_space!(target, free_bytes, stats['additional_bytes'])
      metadata = source_items.map { |item| item.merge('path' => item['name']) }
      UG::Snapshot.publish_tree(target, error: method(:publish_error!)) do |stage|
        copy_tree_items!(source_items, source, stage)
        UG::Snapshot.apply_tree_metadata(stage, metadata, error: method(:metadata_error!))
        restore_content_mismatch! unless account_items_equal?(source_items, tree_items(stage))
        restore_source_changed! unless account_items_equal?(source_items, tree_items(source))
      end
      restore_content_mismatch! unless account_items_equal?(source_items, tree_items(target))
      snapshot_result(stats, source_items.count { |item| item['kind'] == 'file' }, free)
    end

    def self.restore_content_mismatch!
      fail!(77, 'metadata_mismatch', 'restored content does not match the manifest', 'restore the exact final backup again')
    end

    def self.copy_file_stream!(item, source, out)
      Paths.copy_stream(source, out, expected_size: item['bytes'], expected_sha: item['sha256'],
                        src_uid: item['uid'], src_gid: item['gid'], src_mode: item['mode'].to_i(8),
                        error: ->(_reason, _path, _st) { restore_source_changed! })
      true
    rescue SystemCallError
      restore_source_changed!
    end

    def self.write_compact_archive!(manifest, source_root, out)
      category_meta = category_meta_for(source_root)
      payload = JSON.generate('format' => FORMAT, 'categories' => category_meta)
      items = manifest['items'].sort_by { |item| [CATEGORIES.index(item['category']), item['name']] }
      gz = Zlib::GzipWriter.new(out)
      begin
        Gem::Package::TarWriter.new(gz) do |tar|
          tar.add_file_simple(ARCHIVE_META, 0o600, payload.bytesize) { |io| io.write(payload) }
          CATEGORIES.each { |category| tar.mkdir("#{category}/", category_meta[category]['mode'].to_i(8)) }
          items.each do |item|
            path = "#{item['category']}/#{item['name']}"
            source = File.join(source_root, item['category'], item['name'])
            case item['kind']
            when 'dir'
              tar.mkdir("#{path}/", item['mode'].to_i(8))
            when 'symlink'
              tar.add_symlink(path, item['target'], item['mode'].to_i(8))
            when 'file'
              tar.add_file_simple(path, item['mode'].to_i(8), item['bytes']) do |io|
                copy_file_stream!(item, source, io)
              end
            end
          end
        end
      ensure
        gz.close unless gz.closed?
      end
    end

    def self.compact_result(manifest, evidence, now, archive_bytes, archive_sha)
      result('compact', {
        'compact_created' => true, 'compact_copy' => true, 'compact_accepted' => false,
        'independent_restore_required' => true, 'replace_original' => false,
        'approval_required' => true, 'original_preserved' => true, 'preserve' => true,
        'remove' => false, 'removed' => false, 'manifest_sha256' => manifest['manifest_sha256'],
        'backup_sha256' => evidence['backup']['sha256'], 'items' => manifest['items'].length,
        'bytes' => file_bytes(manifest['items']), 'archive_bytes' => archive_bytes,
        'archive_sha256' => archive_sha, 'inactive_since' => manifest['inactive_since'],
        'hold_until' => manifest['hold_until'],
        'hold_active' => manifest['hold_until'].nil? ? nil : now < manifest['hold_until']
      }).merge(reauthorization_result_fields(evidence))
    end

    def self.compact(manifest, source_root, target_path, evidence, now)
      validate_restore_evidence(manifest, evidence, now)
      source = File.expand_path(source_root)
      target = File.expand_path(target_path)
      verify_tree(manifest, category_roots(source))
      UG::Snapshot.ensure_target_absent!(target, error: method(:publish_error!))
      ensure_parent_plain!(target)
      if Paths.overlap?(source, target)
        fail!(76, 'unsafe_restore', 'restore target overlaps the source',
              'choose a separate isolated target')
      end
      UG::Snapshot.publish_file(target, error: method(:publish_error!)) do |_path, io|
        write_compact_archive!(manifest, source, io)
        io.close unless io.closed?
        verify_tree(manifest, category_roots(source))
      end
      archive_sha = Paths.digest_file(target).last
      compact_result(manifest, evidence, now, File.size(target), archive_sha)
    end

    def self.parse_category_meta(raw)
      unless raw.is_a?(String)
        fail!(77, 'metadata_mismatch', 'restored content does not match the manifest',
              'restore the exact final backup again')
      end
      doc = Files.strict_json(raw) rescue nil
      valid = doc.is_a?(Hash) && doc.keys.sort == %w[categories format] && doc['format'] == FORMAT &&
              doc['categories'].is_a?(Hash) && doc['categories'].keys.sort == CATEGORIES.sort &&
              doc['categories'].all? { |_category, meta|
                meta.is_a?(Hash) && meta.keys.sort == %w[gid mode uid] &&
                  meta['mode'].is_a?(String) && meta['mode'].match?(/\A0[0-7]{3}\z/) &&
                  bytes?(meta['uid']) && bytes?(meta['gid'])
              }
      fail!(77, 'metadata_mismatch', 'restored content does not match the manifest', 'restore the exact final backup again') unless valid
      doc['categories']
    end

    def self.restore_archive(manifest, archive_path, target_root, evidence, now, free_bytes: nil)
      validate_restore_evidence(manifest, evidence, now)
      if evidence['restore']['required_bytes'] < file_bytes(manifest['items'])
        fail!(76, 'free_space', 'free space', 'measure enough space for the restored content')
      end
      archive = File.expand_path(archive_path)
      target = File.expand_path(target_root)
      ast = File.lstat(archive) rescue nil
      unless ast && ast.file? && !ast.symlink?
        fail!(76, 'incomplete', 'restore archive is not accessible', 'choose the compact recovery archive')
      end
      UG::Snapshot.ensure_target_absent!(target, error: method(:publish_error!))
      ensure_parent_plain!(target)
      if Paths.overlap?(target, archive)
        fail!(76, 'unsafe_restore', 'restore target overlaps the source',
              'choose a separate isolated target')
      end
      require_free_space!(target, free_bytes, evidence['restore']['required_bytes'])
      target_owner = evidence['restore']['target_owner']
      owner = target_owner ? target_owner.split(':', 2).map { |part| part.to_i } : nil
      UG::Snapshot.publish_tree(target, error: method(:publish_error!)) do |stage|
        begin
          create_category_dirs!(stage)
          create_item_dirs!(stage, manifest['items'])
          items_by_path = manifest['items'].each_with_object({}) do |item, map|
            map["#{item['category']}/#{item['name']}"] = item
          end
          seen = {}
          category_meta = nil
          magic = File.binread(archive, 2)
          io = if magic == "\x1f\x8b".b
                 Zlib::GzipReader.open(archive)
               else
                 File.open(archive, File::RDONLY | File::NOFOLLOW)
               end
          begin
            Gem::Package::TarReader.new(io) do |tar|
              tar.each do |entry|
                raw_name = entry.full_name
                name = raw_name.dup.force_encoding(Encoding::UTF_8)
                restore_content_mismatch! unless name.valid_encoding?
                name = name.sub(%r{\A\./}, '').sub(%r{/+\z}, '')
                if name == ARCHIVE_META
                  restore_content_mismatch! if category_meta || !entry.file?
                  category_meta = parse_category_meta(entry.read)
                  next
                end
                if CATEGORIES.include?(name)
                  restore_content_mismatch! unless entry.directory?
                  next
                end
                parts = name.split('/', -1)
                restore_content_mismatch! unless parts.length >= 2 && CATEGORIES.include?(parts[0]) &&
                  parts[1..].none? { |part| part.empty? || part == '.' || part == '..' }
                item = items_by_path[name]
                restore_content_mismatch! unless item && !seen.key?(name)
                seen[name] = true
                dest = File.join(stage, name)
                case item['kind']
                when 'dir'
                  restore_content_mismatch! unless entry.directory?
                when 'file'
                  restore_content_mismatch! unless entry.file?
                  File.open(dest, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600) do |out|
                    digest = Digest::SHA256.new
                    bytes = 0
                    loop do
                      chunk = entry.read(READ_CHUNK)
                      break if chunk.nil? || chunk.empty?
                      digest.update(chunk)
                      bytes += chunk.bytesize
                      out.write(chunk)
                    end
                    restore_content_mismatch! unless bytes == item['bytes'] && digest.hexdigest == item['sha256']
                  end
                when 'symlink'
                  restore_content_mismatch! unless entry.symlink?
                  link = entry.header.linkname.dup.force_encoding(Encoding::UTF_8)
                  restore_content_mismatch! unless link.valid_encoding? && link == item['target']
                  File.symlink(item['target'], dest)
                end
              end
            end
          ensure
            io.close unless io.closed?
          end
          missing = manifest['items'].reject { |item| item['kind'] == 'dir' }
          restore_content_mismatch! unless missing.all? { |item| seen.key?("#{item['category']}/#{item['name']}") }
          category_meta ||= CATEGORIES.each_with_object({}) do |category, memo|
            memo[category] = { 'mode' => '0755', 'uid' => Process.uid, 'gid' => Process.gid }
          end
          UG::Snapshot.apply_tree_metadata(stage, metadata_entries(manifest['items'], category_meta),
                                           owner: owner, error: method(:metadata_error!))
          verify_tree(manifest, category_roots(stage), target_owner: target_owner)
        rescue Gem::Package::Error, Zlib::Error, EOFError
          restore_content_mismatch!
        end
      end
      verify_tree(manifest, category_roots(target), target_owner: target_owner)
      restore_result(manifest, evidence, now, archive: true)
    end

    def self.maintenance_plan(action, _now)
      if action == 'install'
        fail!(76, 'owner_approval', 'owner approval',
              'prepare and request the timer, then wait for owner approval')
      end
      unless %w[prepare request].include?(action)
        fail!(64, 'usage', 'usage: ug-inventory maintenance prepare|request|tick [options]',
              'call it as the message shows')
      end
      result('maintenance', {
        'action' => action, 'timer_prepared' => true, 'timer_requested' => action == 'request',
        'timer_installed' => false, 'approved' => false, 'auto_install' => false,
        'requires_owner_approval' => true, 'removal_automatic' => false,
        'remove' => false, 'removed' => false, 'deleted' => false, 'preserve' => true
      })
    end

    def self.maintenance_paths_state(paths)
      paths.each_with_object({}) do |(key, path), state|
        st = File.lstat(path)
        state[key] = st.file? ? 'file' : st.directory? ? 'dir' : 'other'
      rescue SystemCallError
        state[key] = 'missing'
      end
    end

    def self.maintenance_tick(manifest, roots, evidence, paths, now)
      verify_restore(manifest, roots, evidence, now)
      handovers = evidence['handovers']
      inactive = evidence['inactive_since']
      valid = flags?(evidence, 'switch_complete', 'independent_operation') && text?(evidence['old_account']) &&
              time?(inactive, now) && handovers.is_a?(Array) && !handovers.empty? &&
              handovers.all? { |t| time?(t, now) }
      fail!(76, 'incomplete_switch', 'incomplete switch') unless valid
      failures = evidence['unresolved_failures']
      fail!(76, 'unresolved_failure', 'unresolved failure') unless failures.is_a?(Array) && failures.all? { |f| text?(f) }
      backup = evidence['backup']
      review_at = [handovers.max, inactive].max + HOLD
      hold_elapsed = now >= review_at
      state = hold_elapsed && failures.empty? ? 'review' : 'held'
      approval_valid = approval_valid?(evidence['approval'], evidence, review_at, now)
      path_state = maintenance_paths_state(paths)
      preserved = %w[old_account final_backup snapshot].each_with_object({}) do |key, out|
        out[key] = path_state.key?(key) ? path_state[key] != 'missing' : true
      end
      result('maintenance', {
        'state' => state, 'action' => 'tick', 'owner_review' => state == 'review',
        'hold_until' => review_at, 'hold_elapsed' => hold_elapsed, 'owner_approval' => approval_valid,
        'unresolved_failures' => failures.length, 'timer_prepared' => false, 'timer_requested' => false,
        'timer_installed' => false, 'approved' => approval_valid, 'auto_install' => false,
        'removal_automatic' => false, 'remove' => false, 'removed' => false, 'deleted' => false,
        'preserve' => true, 'old_account_preserved' => preserved['old_account'],
        'final_backup_preserved' => preserved['final_backup'], 'snapshot_preserved' => preserved['snapshot'],
        'old_account_state' => path_state['old_account'] || 'unobserved',
        'final_backup_state' => path_state['final_backup'] || 'unobserved',
        'snapshot_state' => path_state['snapshot'] || 'unobserved',
        'manifest_sha256' => manifest['manifest_sha256'], 'backup_sha256' => backup['sha256'],
        'inactive_since' => evidence['inactive_since'], 'items' => manifest['items'].length,
        'bytes' => file_bytes(manifest['items'])
      })
    end

    def self.restore_source_changed!
      fail!(76, 'incomplete', 'restore source changed', 'stop writers and restore from a consistent backup again')
    end

    def self.restore_target_inaccessible!
      fail!(76, 'incomplete', 'restore target is not accessible', 'check the isolated target and retry')
    end

    def self.restore_metadata_failed!
      fail!(77, 'metadata_mismatch', 'restore metadata does not match', 'map owners to the intended user and restore again')
    end

    def self.restore_file_item!(item, source, target)
      error = lambda do |reason, _path, _st|
        reason == :target ? restore_target_inaccessible! : restore_source_changed!
      end
      UG::Snapshot.copy_checked_file(item, source, target, error: error)
    end

    def self.restore_symlink_item!(item, source, target)
      st = File.lstat(source) rescue restore_source_changed!
      valid = st.symlink? && st.uid == item['uid'] && st.gid == item['gid'] &&
              format_mode(st) == item['mode']
      restore_source_changed! unless valid
      link = File.readlink(source) rescue restore_source_changed!
      restore_source_changed! unless link.force_encoding(Encoding::UTF_8) == item['target']
      File.symlink(item['target'], target)
      true
    rescue SystemCallError
      restore_target_inaccessible!
    end

    def self.restore_copy(manifest, source_root, target_root, evidence, now, free_bytes: nil)
      validate_restore_evidence(manifest, evidence, now)
      if evidence['restore']['required_bytes'] < file_bytes(manifest['items'])
        fail!(76, 'free_space', 'free space', 'measure enough space for the restored content')
      end
      source = File.expand_path(source_root)
      target = File.expand_path(target_root)
      verify_tree(manifest, category_roots(source))
      UG::Snapshot.ensure_target_absent!(target, error: method(:publish_error!))
      if Paths.overlap?(target, source)
        fail!(76, 'unsafe_restore', 'restore target overlaps the source',
              'choose a separate isolated target')
      end
      ensure_parent_plain!(target)
      require_free_space!(target, free_bytes, evidence['restore']['required_bytes'])
      category_meta = category_meta_for(source)
      target_owner = evidence['restore']['target_owner']
      owner = target_owner ? target_owner.split(':', 2).map { |part| part.to_i } : nil
      UG::Snapshot.publish_tree(target, error: method(:publish_error!)) do |stage|
        write_category_tree!(stage, source, manifest['items'], category_meta, target_owner: owner)
        verify_tree(manifest, category_roots(stage), target_owner: target_owner)
        verify_tree(manifest, category_roots(source))
      end
      verify_tree(manifest, category_roots(target), target_owner: target_owner)
      true
    end

    def self.item_key(item)
      [item['category'], item['name']]
    end

    def self.same_item_content?(left, right)
      %w[kind bytes sha256 target].all? { |field| left[field] == right[field] }
    end

    def self.same_item?(left, right)
      same_item_content?(left, right) && %w[mode uid gid].all? { |field| left[field] == right[field] }
    end

    def self.items_by_key(items)
      items.each_with_object({}) { |item, map| map[item_key(item)] = item }
    end

    def self.account_items(root)
      collect_items(category_roots(File.expand_path(root)))
    end

    def self.account_items_equal?(left, right)
      left_map = items_by_key(left)
      right_map = items_by_key(right)
      return false unless left_map.keys.sort == right_map.keys.sort
      left_map.keys.all? { |key| same_item?(left_map[key], right_map[key]) }
    end

    def self.newer_items_between(old_items, new_items)
      old_map = items_by_key(old_items)
      new_items.reject do |item|
        old = old_map[item_key(item)]
        old && same_item?(old, item)
      end
    end

    def self.held_item_matches?(held_root, item)
      path = File.join(held_root, item['category'], item['name'])
      st = File.lstat(path)
      case item['kind']
      when 'dir'
        st.directory? && !st.symlink?
      when 'symlink'
        st.symlink? && File.readlink(path).force_encoding(Encoding::UTF_8) == item['target']
      when 'file'
        st.file? && !st.symlink? && st.size == item['bytes'] && Paths.digest_file(path).last == item['sha256']
      else false
      end
    rescue SystemCallError, UG::Error, Files::Unsafe
      false
    end

    def self.held_preserves_newer?(held_root, newer_items)
      held_map = items_by_key(account_items(held_root))
      newer_items.all? do |item|
        got = held_map[item_key(item)]
        got && same_item_content?(got, item)
      end
    rescue Error
      newer_items.all? { |item| held_item_matches?(held_root, item) }
    end

    def self.path_exists?(path)
      File.lstat(path)
      true
    rescue Errno::ENOENT
      false
    rescue SystemCallError
      restore_target_inaccessible!
    end

    def self.copy_account_tree!(source_root, target_root)
      source = File.expand_path(source_root)
      target = File.expand_path(target_root)
      items = account_items(source)
      category_meta = category_meta_for(source)
      UG::Snapshot.ensure_target_absent!(target, error: method(:publish_error!))
      ensure_parent_plain!(target)
      if Paths.overlap?(target, source)
        fail!(76, 'unsafe_restore', 'restore target overlaps the source',
              'choose a separate isolated target')
      end
      UG::Snapshot.publish_tree(target, error: method(:publish_error!)) do |stage|
        write_category_tree!(stage, source, items, category_meta)
        restore_content_mismatch! unless account_items_equal?(items, account_items(stage))
        restore_source_changed! unless account_items_equal?(items, account_items(source))
      end
      restore_content_mismatch! unless account_items_equal?(items, account_items(target))
      true
    end

    def self.return_copy(manifest, source_root, target_root, newer_root, held_root, evidence, now)
      validate_restore_evidence(manifest, evidence, now)
      total = manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
      if evidence['restore']['required_bytes'] < total
        fail!(76, 'free_space', 'free space', 'measure enough space for the restored content')
      end
      old_source = File.expand_path(source_root)
      fresh = File.expand_path(newer_root)
      target = File.expand_path(target_root)
      held = held_root ? File.expand_path(held_root) : nil
      verify_tree(manifest, category_roots(old_source))
      new_items = account_items(fresh)
      newer_items = newer_items_between(manifest['items'], new_items)
      has_newer = !account_items_equal?(manifest['items'], new_items)
      held_exists = false
      if has_newer
        fail!(76, 'newer_work', 'newer work', 'copy newer work separately before return') unless held
        if Paths.overlap?(held, old_source) || Paths.overlap?(held, fresh) ||
           Paths.overlap?(held, target)
          fail!(76, 'unsafe_restore', 'restore target overlaps the source',
                'choose a separate isolated target')
        end
        held_exists = path_exists?(held)
        if held_exists
          st = begin
            File.lstat(held)
          rescue SystemCallError
            restore_target_inaccessible!
          end
          unless st.directory? && !st.symlink?
            fail!(76, 'target_exists', 'restore target already exists',
                  'choose a new isolated target and retry')
          end
          unless held_preserves_newer?(held, newer_items)
            fail!(76, 'newer_work', 'newer work',
                  'copy newer work separately before return')
          end
        else
          ensure_parent_plain!(held)
        end
      end
      UG::Snapshot.ensure_target_absent!(target, error: method(:publish_error!))
      ensure_parent_plain!(target)
      if Paths.overlap?(target, old_source) || Paths.overlap?(target, fresh) ||
         (held && Paths.overlap?(target, held))
        fail!(76, 'unsafe_restore', 'restore target overlaps the source', 'choose a separate isolated target')
      end
      created_held = false
      begin
        if has_newer && !held_exists
          copy_account_tree!(fresh, held)
          created_held = true
        end
        restore_copy(manifest, old_source, target, evidence, now)
        if has_newer && !held_preserves_newer?(held, newer_items)
          fail!(76, 'newer_work', 'newer work',
                'copy newer work separately before return')
        end
      rescue StandardError
        UG::Files.remove_tree(held, cleanup: true) if created_held && path_exists?(held)
        raise
      end
      [has_newer, has_newer && !held.nil?]
    end

    def self.return_account(manifest, source_root, target_root, newer_root, held_root, evidence, now, command)
      has_newer, held_newer = return_copy(manifest, source_root, target_root, newer_root, held_root, evidence, now)
      restore_result(manifest, evidence, now).merge(
        'command' => command, 'return_gate' => true, 'restored_old_copy' => true, 'old_copy_verified' => true,
        'newer_work' => has_newer, 'newer_work_present' => has_newer, 'newer_work_preserved' => has_newer,
        'newer_work_preserved_separately' => has_newer, 'held_newer_copy' => held_newer,
        'held_copy_verified' => held_newer, 'newer_source_preserved' => true, 'no_merge' => true,
        'merged' => false, 'merge' => false, 'remove' => false
      )
    end

    def self.newer_work_result_fields(evidence)
      drill = evidence['restore']
      return {} unless drill.is_a?(Hash) && drill['newer_work'].is_a?(Hash)
      newer = drill['newer_work']
      present = newer.key?('present') ? newer['present'] : true
      {
        'newer_work' => present,
        'newer_work_present' => present,
        'newer_work_preserved' => present,
        'merged' => false
      }
    end

    def self.restore_result(manifest, evidence, now, archive: false)
      result('restore', {
        'restored' => true, 'restore_accepted' => true, 'target_verified' => true,
        'source_preserved' => true, 'account_restore' => true, 'archive_restore' => archive,
        'source_kind' => archive ? 'archive' : 'account', 'preserve' => true, 'remove' => false,
        'manifest_sha256' => manifest['manifest_sha256'], 'backup_sha256' => evidence['backup']['sha256'],
        'items' => manifest['items'].length, 'bytes' => file_bytes(manifest['items']),
        'inactive_since' => manifest['inactive_since'], 'hold_until' => manifest['hold_until'],
        'hold_active' => manifest['hold_until'] ? now < manifest['hold_until'] : nil
      }).merge(reauthorization_result_fields(evidence)).merge(newer_work_result_fields(evidence))
    end

    def self.restore(manifest, source_root, target_root, evidence, now, free_bytes: nil)
      restore_copy(manifest, source_root, target_root, evidence, now, free_bytes: free_bytes)
      restore_result(manifest, evidence, now)
    end

    PROGRAM = 'ug-inventory'

    def self.usage!
      raise UG::Error.new(
        64, 'usage',
        'usage: ug-inventory scan|verify|restore|return|retire|space|snapshot|compact|maintenance [options]',
        'call it as the message shows'
      )
    end

    def self.positive_int!(value)
      number = whole_int!(value)
      usage! if number < 1
      number
    end

    def self.whole_int!(value)
      usage! unless value.is_a?(String) && value.match?(/\A\d+\z/)
      value.to_i
    end

    def self.roots_for(opts)
      explicit = %w[data jobs customizations].select { |key| opts.key?(key.to_sym) }
      if opts.key?(:root)
        usage! unless explicit.empty?
        root = opts[:root]
        usage! unless root.is_a?(String) && !root.empty?
        %w[data jobs customizations].each_with_object({}) { |key, roots| roots[key] = File.join(root, key) }
      elsif explicit.length == 3
        %w[data jobs customizations].each_with_object({}) do |key, roots|
          value = opts[key.to_sym]
          usage! unless value.is_a?(String) && !value.empty?
          roots[key] = value
        end
      else
        usage!
      end
    end

    def self.forbid_opts!(opts, *keys)
      usage! if keys.any? { |key| opts.key?(key) }
    end

    def self.need_opts!(opts, *keys)
      usage! unless keys.all? { |key| opts.key?(key) }
    end

    def self.need_strings!(*values)
      usage! unless values.all? { |value| value.is_a?(String) && !value.empty? }
    end

    def self.load_manifest_evidence(opts)
      raw = read_json_text(opts[:manifest], 'manifest', 'manifest is missing or not valid',
                           'run ug-inventory scan first')
      manifest = parse_manifest(raw)
      evidence_raw = read_json_text(opts[:evidence], 'evidence',
                                    'restore evidence is missing or not valid',
                                    'record the isolated restore evidence and retry')
      evidence = parse_document(evidence_raw, 'evidence', 'restore evidence is missing or not valid',
                                'record the isolated restore evidence and retry')
      [manifest, evidence]
    end

    def self.fail_command!(command, json_out, error)
      fields = { 'format' => FORMAT, 'program' => PROGRAM, 'command' => command || 'usage', 'ok' => false }
      if json_out
        puts JSON.generate(fields.merge(UG::Result.error_fields(error, fallback: 'read the reason')).merge('exit' => error.code))
      else
        warn UG::Result.error_line(PROGRAM, error)
      end
      exit error.code
    end

    def self.main(argv)
      if argv == ['help', 'exits']
        puts UG::Result.codes_text
        exit 0
      end
      json_out = argv.include?('--json')
      command = nil
      begin
        args = argv.dup
        command = args.shift
        usage! unless %w[scan verify restore return retire space snapshot compact maintenance].include?(command)
        opts = {}
        now = Time.now.to_i
        inactive_since = nil
        until args.empty?
          arg = args.shift
          if arg == '--json'
            json_out = true
          elsif %w[--prepare --request --tick --install].include?(arg)
            usage! unless command == 'maintenance'
            opts[:action] = arg[2..]
          elsif %w[prepare request tick install].include?(arg)
            usage! unless command == 'maintenance' && !opts.key?(:action)
            opts[:action] = arg
          elsif (match = /\A--([a-z-]+)(?:=(.*))?\z/.match(arg))
            name = match[1]
            value = match[2]
            if name == 'json'
              usage! unless value.nil?
              json_out = true
              next
            end
            if value.nil?
              usage! if args.empty?
              value = args.shift
            end
            case name
            when 'free-bytes'
              opts[:free_bytes] = whole_int!(value)
            when 'inactive-since'
              inactive_since = positive_int!(value)
            when 'now'
              now = positive_int!(value)
            when 'root', 'data', 'jobs', 'customizations', 'source', 'target', 'manifest', 'evidence',
                 'old', 'snapshot', 'previous', 'archive', 'action', 'mode', 'old-account',
                 'final-backup', 'newer', 'new', 'current', 'held'
              key = { 'mode' => :action, 'old-account' => :old_account, 'final-backup' => :final_backup,
                      'newer' => :newer, 'new' => :newer, 'current' => :newer }[name] || name.tr('-', '_').to_sym
              opts[key] = value
            else
              usage!
            end
          else
            usage!
          end
        end
        result = nil
        case command
        when 'restore'
          forbid_opts!(opts, :root, :data, :jobs, :customizations, :old, :snapshot,
                       :previous, :action, :old_account, :final_backup)
          usage! if inactive_since
          need_opts!(opts, :manifest, :evidence, :target)
          usage! if opts.key?(:source) == opts.key?(:archive)
          usage! if opts.key?(:archive) && (opts.key?(:newer) || opts.key?(:held))
          usage! if opts.key?(:held) && !opts.key?(:newer)
          usage! if opts.key?(:newer) && opts.key?(:free_bytes)
          need_strings!(opts[:target])
          %i[source archive newer held].each { |key| need_strings!(opts[key]) if opts.key?(key) }
          manifest, evidence = load_manifest_evidence(opts)
          result = if opts.key?(:newer)
                     return_account(manifest, opts[:source], opts[:target], opts[:newer],
                                    opts[:held], evidence, now, 'restore')
                   elsif opts.key?(:archive)
                     restore_archive(manifest, opts[:archive], opts[:target], evidence, now,
                                     free_bytes: opts[:free_bytes])
                   else
                     restore(manifest, opts[:source], opts[:target], evidence, now, free_bytes: opts[:free_bytes])
                   end
        when 'return'
          forbid_opts!(opts, :root, :data, :jobs, :customizations, :old, :snapshot,
                       :previous, :free_bytes, :archive, :action, :old_account, :final_backup)
          usage! if inactive_since
          need_opts!(opts, :manifest, :evidence, :source, :target, :newer)
          need_strings!(opts[:source], opts[:target], opts[:newer])
          need_strings!(opts[:held]) if opts.key?(:held)
          manifest, evidence = load_manifest_evidence(opts)
          result = return_account(manifest, opts[:source], opts[:target], opts[:newer],
                                  opts[:held], evidence, now, 'return')
        when 'space'
          need_opts!(opts, :old, :snapshot)
          forbid_opts!(opts, :root, :data, :jobs, :customizations, :source, :target,
                       :manifest, :evidence, :previous, :free_bytes, :archive, :action,
                       :old_account, :final_backup, :newer, :held)
          usage! if inactive_since
          need_strings!(opts[:old], opts[:snapshot])
          result = space_report(opts[:old], opts[:snapshot])
        when 'snapshot'
          previous = opts[:previous] || opts[:snapshot]
          usage! unless opts.key?(:source) && previous && opts.key?(:target)
          forbid_opts!(opts, :root, :data, :jobs, :customizations, :manifest, :evidence,
                       :old, :archive, :action, :old_account, :final_backup, :newer, :held)
          usage! if inactive_since
          need_strings!(opts[:source], previous, opts[:target])
          result = snapshot(opts[:source], previous, opts[:target], opts[:free_bytes], now)
        when 'compact'
          need_opts!(opts, :manifest, :evidence, :source, :target)
          forbid_opts!(opts, :root, :data, :jobs, :customizations, :old, :snapshot,
                       :previous, :free_bytes, :archive, :action, :old_account,
                       :final_backup, :newer, :held)
          usage! if inactive_since
          need_strings!(opts[:source], opts[:target])
          manifest, evidence = load_manifest_evidence(opts)
          result = compact(manifest, opts[:source], opts[:target], evidence, now)
        when 'maintenance'
          action = opts[:action] || (opts.key?(:manifest) || opts.key?(:evidence) || opts.key?(:root) ? 'tick' : 'prepare')
          if %w[prepare request install].include?(action)
            result = maintenance_plan(action, now)
          elsif action == 'tick'
            forbid_opts!(opts, :source, :target, :archive, :previous, :old, :free_bytes, :newer, :held)
            usage! if inactive_since
            need_opts!(opts, :manifest, :evidence)
            roots = roots_for(opts)
            manifest, evidence = load_manifest_evidence(opts)
            paths = {}
            %w[old_account final_backup snapshot].each do |key|
              paths[key] = opts[key.to_sym] if opts.key?(key.to_sym)
            end
            need_strings!(*paths.values)
            result = maintenance_tick(manifest, roots, evidence, paths, now)
          else
            usage!
          end
        else
          forbid_opts!(opts, :source, :target, :archive, :old, :snapshot, :previous,
                       :free_bytes, :action, :old_account, :final_backup, :newer, :held)
          roots = roots_for(opts)
          if command == 'scan'
            forbid_opts!(opts, :manifest, :evidence)
            result = build_manifest(roots, inactive_since: inactive_since, now: now)
          else
            usage! if inactive_since
            need_opts!(opts, :manifest, :evidence)
            manifest, evidence = load_manifest_evidence(opts)
            if command == 'verify'
              verify_restore(manifest, roots, evidence, now)
              result = verify_result(manifest, evidence)
            else
              result = retire_result(manifest, roots, evidence, now)
            end
          end
        end
        if json_out
          puts JSON.generate(result)
        else
          text = case command
                 when 'scan'
                   hold = result['hold_active'].nil? ? 'always' : result['hold_active'] ? 'hold' : 'review'
                   "ug-inventory: #{result['summary']['items']} items; preserve=#{hold}; nothing was changed"
                 when 'verify'
                   'ug-inventory: restored content matches the manifest; nothing was changed'
                 when 'restore'
                   'ug-inventory: restored content matches the manifest on the new target; nothing was removed'
                 when 'return'
                   'ug-inventory: return gate kept restored old copy and held newer copy separate; nothing was removed'
                 when 'space'
                   shared = result['shared_bytes']
                   additional = result['additional_bytes']
                   recoverable = result['recoverable_bytes']
                   "ug-inventory: shared=#{shared} additional=#{additional} recoverable=#{recoverable}; nothing was changed"
                 when 'snapshot'
                   'ug-inventory: snapshot created and verified; previous snapshot preserved'
                 when 'compact'
                   'ug-inventory: compact recovery copy created; original kept until independent restore and approval'
                 when 'maintenance'
                   "ug-inventory: maintenance #{result['action']}; nothing was removed or changed"
                 else
                   'ug-inventory: owner review ready; nothing was removed or changed'
                 end
          puts text
        end
        exit 0
      rescue UG::Error => error
        fail_command!(command, json_out, error)
      rescue StandardError
        crash = UG::Error.new(70, 'crashed', 'the inventory command failed unexpectedly',
                              'read the log and fix the program')
        fail_command!(command, json_out, crash)
      end
    end
  end
end
