require 'digest'
require 'json'
require 'rubygems/package'
require 'zlib'
require_relative 'rules'
require_relative '../core/lib/snapshot'

module UG
  module Transfer
    def self.category_roots(root)
      CATEGORIES.each_with_object({}) { |category, roots| roots[category] = File.join(root, category) }
    end

    def self.format_mode(st)
      format('%04o', st.mode & 0o7777)
    end

    def self.utf8!(value, what)
      text = value.dup.force_encoding(Encoding::UTF_8)
      fail!(77, 'unsafe', "inventory #{what} is not valid text", 'check the item and scan again') unless text.valid_encoding?
      text
    end

    def self.read_digest(path, lst)
      UG::Snapshot.digest_file(path, lst: lst)
    rescue UG::Snapshot::Changed, UG::Snapshot::TooLarge
      fail!(76, 'incomplete', 'item changed while reading', 'stop writers and scan again')
    rescue SystemCallError
      fail!(76, 'incomplete', 'inventory location is not accessible', 'check every inventory location and scan again')
    end

    def self.scan_category(category, root)
      st = begin
        File.lstat(root)
      rescue SystemCallError
        nil
      end
      fail!(76, 'incomplete', 'incomplete inventory', 'check every inventory location and scan again') unless st && st.directory? && !st.symlink?
      items = []
      walk = lambda do |dir, rel|
        children = begin
          Dir.children(dir)
        rescue SystemCallError
          fail!(76, 'incomplete', 'inventory location is not accessible', 'check every inventory location and scan again')
        end
        names = children.map { |child| utf8!(child, 'name') }.sort
        names.each do |name|
          full = File.join(dir, name)
          relative = rel.empty? ? name : "#{rel}/#{name}"
          st = begin
            File.lstat(full)
          rescue SystemCallError
            fail!(76, 'incomplete', 'inventory location is not accessible', 'check every inventory location and scan again')
          end
          if st.symlink?
            target = begin
              File.readlink(full)
            rescue SystemCallError
              fail!(76, 'incomplete', 'inventory location is not accessible', 'check every inventory location and scan again')
            end
            target = utf8!(target, 'link target')
            items << {
              'category' => category, 'name' => relative, 'kind' => 'symlink',
              'bytes' => target.bytesize, 'sha256' => Digest::SHA256.hexdigest(target),
              'mode' => format_mode(st), 'uid' => st.uid, 'gid' => st.gid, 'target' => target,
              'dev' => st.dev, 'ino' => st.ino
            }
          elsif st.directory?
            items << {
              'category' => category, 'name' => relative, 'kind' => 'dir',
              'bytes' => 0, 'sha256' => Digest::SHA256.hexdigest(''),
              'mode' => format_mode(st), 'uid' => st.uid, 'gid' => st.gid,
              'dev' => st.dev, 'ino' => st.ino
            }
            walk.call(full, relative)
          elsif st.file?
            bytes, sha = read_digest(full, st)
            items << {
              'category' => category, 'name' => relative, 'kind' => 'file',
              'bytes' => bytes, 'sha256' => sha,
              'mode' => format_mode(st), 'uid' => st.uid, 'gid' => st.gid,
              'dev' => st.dev, 'ino' => st.ino
            }
          else
            fail!(77, 'unsafe', 'inventory holds an unsupported item type', 'remove or replace the special file, then scan again')
          end
        end
      end
      walk.call(root, '')
      items
    rescue Error
      raise
    rescue SystemCallError
      fail!(76, 'incomplete', 'inventory location is not accessible', 'check every inventory location and scan again')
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
      fail!(77, 'metadata_mismatch', 'manifest item is not valid', 'scan the inventory again') unless item.is_a?(Hash)
      required = %w[category name kind bytes sha256 mode uid gid]
      kind = item['kind']
      valid = (item.keys - SCAN_FIELDS).empty? && required.all? { |key| item.key?(key) } &&
        CATEGORIES.include?(item['category']) && text?(item['name']) && plain_name?(item['name']) &&
        %w[file dir symlink].include?(kind) && bytes?(item['bytes']) && digest?(item['sha256']) &&
        item['mode'].is_a?(String) && item['mode'].match?(/\A[0-7]{4}\z/) &&
        item['uid'].is_a?(Integer) && item['uid'] >= 0 &&
        item['gid'].is_a?(Integer) && item['gid'] >= 0
      if valid
        valid = if kind == 'symlink'
                  item['target'].is_a?(String) && !item['target'].empty?
                else
                  !item.key?('target')
                end
      end
      fail!(77, 'metadata_mismatch', 'manifest item is not valid', 'scan the inventory again') unless valid
      item
    end

    def self.summary_for(items)
      categories = {}
      CATEGORIES.each do |category|
        own = items.select { |i| i['category'] == category }
        categories[category] = {
          'items' => own.length,
          'files' => own.count { |i| i['kind'] == 'file' },
          'dirs' => own.count { |i| i['kind'] == 'dir' },
          'symlinks' => own.count { |i| i['kind'] == 'symlink' },
          'bytes' => own.select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
        }
      end
      {
        'items' => items.length,
        'files' => items.count { |i| i['kind'] == 'file' },
        'dirs' => items.count { |i| i['kind'] == 'dir' },
        'symlinks' => items.count { |i| i['kind'] == 'symlink' },
        'bytes' => items.select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] },
        'categories' => categories
      }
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
        parent = File.dirname(expanded.first)
        st = begin
          File.lstat(parent)
        rescue SystemCallError
          nil
        end
        fail!(76, 'incomplete', 'incomplete inventory', 'check every inventory location and scan again') unless st && st.directory? && !st.symlink?
      end
    end

    def self.collect_items(roots)
      check_scan_roots!(roots)
      CATEGORIES.flat_map { |category| scan_category(category, roots.fetch(category)) }
                 .map { |item| canonical_item(item) }
                 .sort_by { |item| [CATEGORIES.index(item['category']), item['name']] }
    end

    def self.build_manifest(roots, inactive_since: nil, now: Time.now.to_i)
      if !inactive_since.nil?
        fail!(64, 'usage', '--inactive-since needs a past Unix time', 'call it as the message shows') unless inactive_since.is_a?(Integer) && inactive_since.between?(1, now)
      end
      items = collect_items(roots)
      hold_until = inactive_since ? inactive_since + HOLD : nil
      hold_active = hold_until ? now < hold_until : nil
      {
        'format' => FORMAT,
        'program' => 'ug-inventory',
        'command' => 'scan',
        'ok' => true,
        'state' => 'ok',
        'complete' => true,
        'categories' => CATEGORIES,
        'items' => items,
        'summary' => summary_for(items),
        'inactive_since' => inactive_since,
        'hold_until' => hold_until,
        'hold_active' => hold_active,
        'preserve' => true,
        'manifest_sha256' => manifest_digest(items, inactive_since)
      }
    end

    def self.read_json_text(path, id, text, action)
      fail!(76, id, text, action) unless path.is_a?(String) && !path.empty?
      st = begin
        File.lstat(path)
      rescue SystemCallError
        nil
      end
      fail!(76, id, text, action) unless st && st.file? && !st.symlink? && st.size <= MAX_JSON
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
          data = file.read(MAX_JSON + 1)
          after = file.stat
          unless after.dev == st.dev && after.ino == st.ino && after.size == st.size
            fail!(76, id, text, action)
          end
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
      UG::Evidence.parse_document(raw)
    rescue UG::Evidence::Error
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
        (doc['inactive_since'].nil? || (doc['inactive_since'].is_a?(Integer) && doc['inactive_since'] >= 1))
      if valid
        if doc['inactive_since']
          valid = doc['hold_until'] == doc['inactive_since'] + HOLD &&
            (doc['hold_active'] == true || doc['hold_active'] == false)
        else
          valid = doc['hold_until'].nil? && doc['hold_active'].nil?
        end
      end
      fail!(77, 'metadata_mismatch', 'manifest is not valid', 'scan the inventory again') unless valid
      items = doc['items'].map { |item| canonical_item(validate_item!(item)) }
      fail!(77, 'metadata_mismatch', 'manifest digest does not match', 'scan a complete inventory again') unless manifest_digest(items, doc['inactive_since']) == doc['manifest_sha256']
      fail!(77, 'metadata_mismatch', 'manifest summary does not match', 'scan a complete inventory again') unless doc['summary'] == summary_for(items)
      result = {}
      doc.each { |key, value| result[key] = value }
      result['items'] = items
      result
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
      expected_map = {}
      expected.each { |item| expected_map[[item['category'], item['name']]] = item }
      actual_map = {}
      actual.each { |item| actual_map[[item['category'], item['name']]] = item }
      fail!(77, 'metadata_mismatch', 'restored content does not match the manifest', 'restore the exact final backup again') unless expected_map.keys.sort == actual_map.keys.sort
      expected_map.keys.sort.each do |key|
        want = expected_map[key]
        got = actual_map[key]
        target_ok = if want['kind'] == 'symlink'
                      got['kind'] == 'symlink' && got['target'] == want['target']
                    else
                      !got.key?('target')
                    end
        owner_ok = if target_owner
                     uid, gid = target_owner.split(':', 2)
                     got['uid'].to_s == uid && got['gid'].to_s == gid
                   else
                     got['uid'] == want['uid'] && got['gid'] == want['gid']
                   end
        unless got['kind'] == want['kind'] && got['bytes'] == want['bytes'] &&
               got['sha256'] == want['sha256'] && got['mode'] == want['mode'] &&
               target_ok && owner_ok
          fail!(77, 'metadata_mismatch', 'restored content does not match the manifest', 'restore the exact final backup again')
        end
      end
      true
    rescue Error
      raise
    rescue SystemCallError
      fail!(76, 'incomplete', 'restore location is not accessible', 'check the isolated restore and retry')
    end

    def self.validate_restore_evidence(manifest, evidence, now)
      fail!(76, 'restore_not_accepted', 'restore not accepted', 'supply restore evidence for this manifest') unless evidence.is_a?(Hash)
      only_fields(evidence, VERIFY_FIELDS)
      check_restore(evidence, now)
      unless evidence['manifest_sha256'] == manifest['manifest_sha256']
        fail!(76, 'restore_not_accepted', 'restore not accepted', 'verify the exact final backup and manifest')
      end
      if manifest['inactive_since'] && evidence['inactive_since'] != manifest['inactive_since']
        fail!(77, 'metadata_mismatch', 'metadata mismatch', 'use the inventory inactive time and verify again')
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
        direct = %w[credential_references credential_values_copied session_copied old_account_preserved].any? { |key| drill.key?(key) }
        return {} unless direct
        reauth = drill
      end
      {
        'reauthorization_required' => true,
        'credential_references' => reauth['credential_references'].length,
        'credential_values_copied' => false,
        'session_copied' => false,
        'old_account_preserved' => true
      }
    end

    def self.verify_result(manifest, evidence)
      total = manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
      {
        'format' => FORMAT,
        'program' => 'ug-inventory',
        'command' => 'verify',
        'ok' => true,
        'state' => 'ok',
        'restore_accepted' => true,
        'manifest_sha256' => manifest['manifest_sha256'],
        'backup_sha256' => evidence['backup']['sha256'],
        'items' => manifest['items'].length,
        'bytes' => total,
        'inactive_since' => manifest['inactive_since'],
        'hold_until' => manifest['hold_until'],
        'hold_active' => manifest['hold_active'],
        'preserve' => true
      }.merge(reauthorization_result_fields(evidence))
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
        if old_reference?(item['name'], old_account) || (item['kind'] == 'symlink' && old_reference?(item['target'], old_account))
          fail!(76, 'old_dependency', 'old dependency', 'remove the old path, user and launch label references before retirement')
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
      total = manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
      {
        'format' => FORMAT,
        'program' => 'ug-inventory',
        'command' => 'retire',
        'ok' => true,
        'state' => 'review',
        'owner_review' => true,
        'remove' => false,
        'restore_accepted' => true,
        'preserve' => true,
        'manifest_sha256' => manifest['manifest_sha256'],
        'backup_sha256' => evidence['backup']['sha256'],
        'items' => manifest['items'].length,
        'bytes' => total,
        'inactive_since' => evidence['inactive_since'],
        'hold_until' => review,
        'hold_active' => false
      }.merge(reauthorization_result_fields(evidence))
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
      combined = shared + old_only + snapshot_only
      {
        'old_logical_bytes' => old_logical,
        'snapshot_logical_bytes' => snapshot_logical,
        'logical_bytes' => old_logical + snapshot_logical,
        'shared_bytes' => shared,
        'old_only_bytes' => old_only,
        'snapshot_only_bytes' => snapshot_only,
        'additional_bytes' => snapshot_only,
        'recoverable_bytes' => old_only,
        'combined_bytes' => combined,
        'old_blocks' => old_blocks.length,
        'snapshot_blocks' => snapshot_blocks.length,
        'shared_blocks' => shared_keys.length
      }
    end

    def self.space_report(old_root, snapshot_root)
      old_items = tree_items(old_root)
      snapshot_items = tree_items(snapshot_root)
      stats = space_stats_items(old_items, snapshot_items)
      {
        'format' => FORMAT,
        'program' => 'ug-inventory',
        'command' => 'space',
        'ok' => true,
        'state' => 'ok',
        'counted_once' => true,
        'preserve' => true,
        'remove' => false
      }.merge(stats)
    end

    def self.tree_items_equal?(left, right)
      left_by = {}
      left.each { |item| left_by[item['name']] = item }
      right_by = {}
      right.each { |item| right_by[item['name']] = item }
      return false unless left_by.keys.sort == right_by.keys.sort
      fields = %w[kind bytes sha256 mode uid gid target]
      left_by.keys.all? { |name| fields.all? { |field| left_by[name][field] == right_by[name][field] } }
    end

    def self.ensure_parent_plain!(target)
      parent_st = begin
        File.lstat(File.dirname(target))
      rescue SystemCallError
        nil
      end
      restore_target_inaccessible! unless parent_st && parent_st.directory? && !parent_st.symlink?
    end

    def self.paths_overlap?(left, right)
      return true if left == right
      left.start_with?(right.end_with?('/') ? right : "#{right}/") ||
        right.start_with?(left.end_with?('/') ? left : "#{left}/")
    end

    def self.available_bytes(path)
      free = Files.available_bytes(path)
      fail!(76, 'free_space', 'free space', 'free space or choose another target') unless free
      free
    end

    def self.copy_tree_items!(items, source_root, stage_root)
      items.select { |item| item['kind'] == 'dir' }
           .sort_by { |item| [item['name'].count('/'), item['name']] }
           .each do |item|
        begin
          Dir.mkdir(File.join(stage_root, item['name']), 0o700)
        rescue SystemCallError
          restore_target_inaccessible!
        end
      end
      items.each do |item|
        next if item['kind'] == 'dir'
        source = File.join(source_root, item['name'])
        target = File.join(stage_root, item['name'])
        if item['kind'] == 'file'
          restore_file_item!(item, source, target)
        else
          restore_symlink_item!(item, source, target)
        end
      end
    end

    def self.apply_tree_metadata!(items, root)
      items.select { |item| item['kind'] == 'dir' }
           .sort_by { |item| [-item['name'].count('/'), item['name']] }
           .each do |item|
        path = File.join(root, item['name'])
        restore_owner!(path, item['uid'], item['gid'])
        restore_mode!(path, item['mode'].to_i(8))
      end
      items.each do |item|
        next if item['kind'] == 'dir'
        path = File.join(root, item['name'])
        restore_owner!(path, item['uid'], item['gid'])
        restore_mode!(path, item['mode'].to_i(8)) if item['kind'] == 'file'
      end
    end

    def self.snapshot_result(stats, files, free_bytes)
      {
        'format' => FORMAT,
        'program' => 'ug-inventory',
        'command' => 'snapshot',
        'ok' => true,
        'state' => 'ok',
        'snapshot_created' => true,
        'target_verified' => true,
        'previous_preserved' => true,
        'preserve' => true,
        'remove' => false,
        'files' => files,
        'bytes' => stats['snapshot_logical_bytes'],
        'logical_bytes' => stats['snapshot_logical_bytes'],
        'shared_bytes' => stats['shared_bytes'],
        'additional_bytes' => stats['additional_bytes'],
        'free_bytes' => free_bytes,
        'combined_bytes' => stats['combined_bytes']
      }
    end

    def self.snapshot(source_root, previous_root, target_root, free_bytes, _now)
      source = File.expand_path(source_root)
      previous = File.expand_path(previous_root)
      target = File.expand_path(target_root)
      source_items = tree_items(source)
      previous_items = tree_items(previous)
      stats = space_stats_items(previous_items, source_items)
      ensure_target_absent!(target)
      ensure_parent_plain!(target)
      if paths_overlap?(target, source) || paths_overlap?(target, previous)
        fail!(76, 'unsafe_restore', 'restore target overlaps the source', 'choose a separate isolated target')
      end
      free = free_bytes.nil? ? available_bytes(File.dirname(target)) : free_bytes
      if free < stats['additional_bytes']
        fail!(76, 'free_space', 'free space', 'free space or choose another target')
      end
      stage = staging_sibling(target)
      renamed = false
      begin
        copy_tree_items!(source_items, source, stage)
        apply_tree_metadata!(source_items, stage)
        staged_items = tree_items(stage)
        restore_content_mismatch! unless tree_items_equal?(source_items, staged_items)
        after_items = tree_items(source)
        restore_source_changed! unless tree_items_equal?(source_items, after_items)
        ensure_target_absent!(target)
        begin
          File.rename(stage, target)
        rescue Errno::EEXIST, Errno::ENOTEMPTY
          fail!(76, 'target_exists', 'restore target already exists', 'choose a new isolated target and retry')
        rescue SystemCallError
          restore_target_inaccessible!
        end
        renamed = true
      ensure
        remove_created_tree(stage) unless renamed
      end
      final_items = tree_items(target)
      restore_content_mismatch! unless tree_items_equal?(source_items, final_items)
      snapshot_result(stats, source_items.count { |item| item['kind'] == 'file' }, free)
    end

    def self.restore_content_mismatch!
      fail!(77, 'metadata_mismatch', 'restored content does not match the manifest', 'restore the exact final backup again')
    end

    def self.open_staging_file(target)
      parent = File.dirname(target)
      base = File.basename(target)
      n = 0
      loop do
        candidate = File.join(parent, ".#{base}.ug-compact.#{Process.pid}.#{n}")
        begin
          file = File.open(candidate, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
          return [candidate, file]
        rescue Errno::EEXIST
          n += 1
        rescue SystemCallError
          restore_target_inaccessible!
        end
      end
    end

    def self.copy_file_stream!(item, source, out)
      error = lambda do |reason, _path, _st|
        restore_source_changed!
      end
      UG::Snapshot.copy_stream(source, out, expected_size: item['bytes'], expected_sha: item['sha256'],
                               src_uid: item['uid'], src_gid: item['gid'],
                               src_mode: item['mode'].to_i(8), error: error)
      true
    rescue SystemCallError
      restore_source_changed!
    end

    def self.write_compact_archive!(manifest, source_root, out)
      category_meta = {}
      CATEGORIES.each do |category|
        st = begin
          File.lstat(File.join(source_root, category))
        rescue SystemCallError
          restore_source_changed!
        end
        restore_source_changed! unless st.directory? && !st.symlink?
        category_meta[category] = { 'mode' => format_mode(st), 'uid' => st.uid, 'gid' => st.gid }
      end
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
      total = manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
      {
        'format' => FORMAT,
        'program' => 'ug-inventory',
        'command' => 'compact',
        'ok' => true,
        'state' => 'ok',
        'compact_created' => true,
        'compact_copy' => true,
        'compact_accepted' => false,
        'independent_restore_required' => true,
        'replace_original' => false,
        'approval_required' => true,
        'original_preserved' => true,
        'preserve' => true,
        'remove' => false,
        'removed' => false,
        'manifest_sha256' => manifest['manifest_sha256'],
        'backup_sha256' => evidence['backup']['sha256'],
        'items' => manifest['items'].length,
        'bytes' => total,
        'archive_bytes' => archive_bytes,
        'archive_sha256' => archive_sha,
        'inactive_since' => manifest['inactive_since'],
        'hold_until' => manifest['hold_until'],
        'hold_active' => manifest['hold_until'].nil? ? nil : now < manifest['hold_until']
      }.merge(reauthorization_result_fields(evidence))
    end

    def self.compact(manifest, source_root, target_path, evidence, now)
      validate_restore_evidence(manifest, evidence, now)
      source = File.expand_path(source_root)
      target = File.expand_path(target_path)
      verify_tree(manifest, category_roots(source))
      ensure_target_absent!(target)
      ensure_parent_plain!(target)
      if paths_overlap?(source, target) || paths_overlap?(target, source)
        fail!(76, 'unsafe_restore', 'restore target overlaps the source', 'choose a separate isolated target')
      end
      stage_path, stage_io = open_staging_file(target)
      renamed = false
      begin
        write_compact_archive!(manifest, source, stage_io)
        stage_io.close unless stage_io.closed?
        verify_tree(manifest, category_roots(source))
        ensure_target_absent!(target)
        begin
          File.rename(stage_path, target)
        rescue Errno::EEXIST, Errno::ENOTEMPTY
          fail!(76, 'target_exists', 'restore target already exists', 'choose a new isolated target and retry')
        rescue SystemCallError
          restore_target_inaccessible!
        end
        renamed = true
      ensure
        stage_io.close unless stage_io.closed?
        if !renamed && stage_path && (File.exist?(stage_path) || File.symlink?(stage_path))
          begin
            File.unlink(stage_path)
          rescue SystemCallError
            nil
          end
        end
      end
      archive_sha = UG::Snapshot.digest_file(target).last
      compact_result(manifest, evidence, now, File.size(target), archive_sha)
    end

    def self.parse_category_meta(raw)
      fail!(77, 'metadata_mismatch', 'restored content does not match the manifest', 'restore the exact final backup again') unless raw.is_a?(String)
      doc = begin
        UG::Evidence.parse_document(raw)
      rescue UG::Evidence::Error
        nil
      end
      valid = doc.is_a?(Hash) && doc.keys.sort == %w[categories format] && doc['format'] == FORMAT &&
        doc['categories'].is_a?(Hash) && doc['categories'].keys.sort == CATEGORIES.sort
      if valid
        valid = doc['categories'].all? do |_category, meta|
          meta.is_a?(Hash) && meta.keys.sort == %w[gid mode uid] &&
            meta['mode'].is_a?(String) && meta['mode'].match?(/\A0[0-7]{3}\z/) &&
            bytes?(meta['uid']) && bytes?(meta['gid'])
        end
      end
      fail!(77, 'metadata_mismatch', 'restored content does not match the manifest', 'restore the exact final backup again') unless valid
      doc['categories']
    end

    def self.apply_archive_metadata!(manifest, stage, category_meta, target_owner)
      owner = target_owner ? target_owner.split(':', 2).map { |part| part.to_i } : nil
      restore_owner!(stage, owner[0], owner[1]) if owner
      CATEGORIES.each do |category|
        meta = category_meta[category]
        uid, gid = owner || [meta['uid'], meta['gid']]
        restore_owner!(File.join(stage, category), uid, gid)
      end
      manifest['items'].each do |item|
        uid, gid = owner || [item['uid'], item['gid']]
        restore_owner!(File.join(stage, item['category'], item['name']), uid, gid)
      end
      manifest['items'].each do |item|
        next unless item['kind'] == 'file'
        restore_mode!(File.join(stage, item['category'], item['name']), item['mode'].to_i(8))
      end
      dirs = []
      manifest['items'].each do |item|
        next unless item['kind'] == 'dir'
        dirs << [item['name'].count('/') + 1, File.join(stage, item['category'], item['name']), item['mode'].to_i(8)]
      end
      CATEGORIES.each do |category|
        dirs << [0, File.join(stage, category), category_meta[category]['mode'].to_i(8)]
      end
      dirs.sort_by { |depth, path, _mode| [-depth, path] }.each do |_depth, path, mode|
        restore_mode!(path, mode)
      end
    end

    def self.restore_archive(manifest, archive_path, target_root, evidence, now, free_bytes: nil)
      validate_restore_evidence(manifest, evidence, now)
      total = manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
      if evidence['restore']['required_bytes'] < total
        fail!(76, 'free_space', 'free space', 'measure enough space for the restored content')
      end
      archive = File.expand_path(archive_path)
      target = File.expand_path(target_root)
      ast = begin
        File.lstat(archive)
      rescue SystemCallError
        nil
      end
      fail!(76, 'incomplete', 'restore archive is not accessible', 'choose the compact recovery archive') unless ast && ast.file? && !ast.symlink?
      ensure_target_absent!(target)
      ensure_parent_plain!(target)
      if paths_overlap?(target, archive) || paths_overlap?(archive, target)
        fail!(76, 'unsafe_restore', 'restore target overlaps the source', 'choose a separate isolated target')
      end
      free = free_bytes.nil? ? available_bytes(File.dirname(target)) : free_bytes
      if free < evidence['restore']['required_bytes']
        fail!(76, 'free_space', 'free space', 'free space or choose another target')
      end
      target_owner = evidence['restore']['target_owner']
      stage = staging_sibling(target)
      renamed = false
      begin
        CATEGORIES.each { |category| Dir.mkdir(File.join(stage, category), 0o700) }
        manifest['items'].select { |item| item['kind'] == 'dir' }
                     .sort_by { |item| [item['name'].count('/'), item['name']] }
                     .each { |item| Dir.mkdir(File.join(stage, item['category'], item['name']), 0o700) }
        items_by_path = {}
        manifest['items'].each { |item| items_by_path["#{item['category']}/#{item['name']}"] = item }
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
        restore_content_mismatch! unless manifest['items'].reject { |item| item['kind'] == 'dir' }
                                             .all? { |item| seen.key?("#{item['category']}/#{item['name']}") }
        category_meta ||= CATEGORIES.each_with_object({}) do |category, memo|
          memo[category] = { 'mode' => '0755', 'uid' => Process.uid, 'gid' => Process.gid }
        end
        apply_archive_metadata!(manifest, stage, category_meta, target_owner)
        verify_tree(manifest, category_roots(stage), target_owner: target_owner)
        ensure_target_absent!(target)
        begin
          File.rename(stage, target)
        rescue Errno::EEXIST, Errno::ENOTEMPTY
          fail!(76, 'target_exists', 'restore target already exists', 'choose a new isolated target and retry')
        rescue SystemCallError
          restore_target_inaccessible!
        end
        renamed = true
      rescue Gem::Package::Error, Zlib::Error, EOFError
        restore_content_mismatch!
      ensure
        remove_created_tree(stage) unless renamed
      end
      verify_tree(manifest, category_roots(target), target_owner: target_owner)
      restore_result(manifest, evidence, now, archive: true)
    end

    def self.maintenance_plan(action, _now)
      if action == 'install'
        fail!(76, 'owner_approval', 'owner approval', 'prepare and request the timer, then wait for owner approval')
      end
      fail!(64, 'usage', 'usage: ug-inventory maintenance prepare|request|tick [options]', 'call it as the message shows') unless %w[prepare request].include?(action)
      {
        'format' => FORMAT,
        'program' => 'ug-inventory',
        'command' => 'maintenance',
        'ok' => true,
        'state' => 'ok',
        'action' => action,
        'timer_prepared' => true,
        'timer_requested' => action == 'request',
        'timer_installed' => false,
        'approved' => false,
        'auto_install' => false,
        'requires_owner_approval' => true,
        'removal_automatic' => false,
        'remove' => false,
        'removed' => false,
        'deleted' => false,
        'preserve' => true
      }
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
      fail!(76, 'incomplete_switch', 'incomplete switch') unless flags?(evidence, 'switch_complete', 'independent_operation') &&
        text?(evidence['old_account']) && time?(inactive, now) && handovers.is_a?(Array) &&
        !handovers.empty? && handovers.all? { |t| time?(t, now) }
      failures = evidence['unresolved_failures']
      fail!(76, 'unresolved_failure', 'unresolved failure') unless failures.is_a?(Array) && failures.all? { |f| text?(f) }
      backup = evidence['backup']
      last = handovers.max
      review_at = [last, inactive].max + HOLD
      hold_elapsed = now >= review_at
      state = hold_elapsed && failures.empty? ? 'review' : 'held'
      approval_valid = approval_valid?(evidence['approval'], evidence, review_at, now)
      path_state = maintenance_paths_state(paths)
      preserved = {}
      %w[old_account final_backup snapshot].each do |key|
        preserved[key] = path_state.key?(key) ? path_state[key] != 'missing' : true
      end
      {
        'format' => FORMAT,
        'program' => 'ug-inventory',
        'command' => 'maintenance',
        'ok' => true,
        'state' => state,
        'action' => 'tick',
        'owner_review' => state == 'review',
        'hold_until' => review_at,
        'hold_elapsed' => hold_elapsed,
        'owner_approval' => approval_valid,
        'unresolved_failures' => failures.length,
        'timer_prepared' => false,
        'timer_requested' => false,
        'timer_installed' => false,
        'approved' => approval_valid,
        'auto_install' => false,
        'removal_automatic' => false,
        'remove' => false,
        'removed' => false,
        'deleted' => false,
        'preserve' => true,
        'old_account_preserved' => preserved['old_account'],
        'final_backup_preserved' => preserved['final_backup'],
        'snapshot_preserved' => preserved['snapshot'],
        'old_account_state' => path_state['old_account'] || 'unobserved',
        'final_backup_state' => path_state['final_backup'] || 'unobserved',
        'snapshot_state' => path_state['snapshot'] || 'unobserved',
        'manifest_sha256' => manifest['manifest_sha256'],
        'backup_sha256' => backup['sha256'],
        'inactive_since' => evidence['inactive_since'],
        'items' => manifest['items'].length,
        'bytes' => manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
      }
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

    def self.restore_owner!(path, uid, gid)
      st = File.lstat(path)
      File.lchown(uid, gid, path) unless st.uid == uid && st.gid == gid
    rescue SystemCallError
      restore_metadata_failed!
    end

    def self.restore_mode!(path, mode)
      File.chmod(mode, path)
    rescue SystemCallError
      restore_metadata_failed!
    end

    def self.restore_file_item!(item, source, target)
      error = lambda do |reason, path, _st|
        if reason == :exists || path == target
          restore_target_inaccessible!
        else
          restore_source_changed!
        end
      end
      begin
        Paths.copy_file(source, target, mode: 0o600,
                        expected_sha: item['sha256'], expected_size: item['bytes'],
                        src_uid: item['uid'], src_gid: item['gid'],
                        src_mode: item['mode'].to_i(8), error: error)
      rescue SystemCallError
        restore_target_inaccessible!
      end
      after = Files.lstat(source)
      bad = Paths.file_problem(source, after, uid: item['uid'], mode: item['mode'].to_i(8))
      unless bad.nil? && after.gid == item['gid'] && after.size == item['bytes']
        restore_source_changed!
      end
      true
    end

    def self.staging_sibling(target)
      parent = File.dirname(target)
      base = File.basename(target)
      n = 0
      loop do
        candidate = File.join(parent, ".#{base}.ug-restore.#{Process.pid}.#{n}")
        begin
          Dir.mkdir(candidate, 0o700)
          return candidate
        rescue Errno::EEXIST
          n += 1
        rescue SystemCallError
          restore_target_inaccessible!
        end
      end
    end

    def self.remove_created_tree(path)
      st = File.lstat(path)
      if st.directory? && !st.symlink?
        begin
          File.chmod(0o700, path)
        rescue SystemCallError
          nil
        end
        Dir.children(path).each { |name| remove_created_tree(File.join(path, name)) }
        Dir.rmdir(path)
      else
        File.unlink(path)
      end
    rescue SystemCallError
      nil
    end

    def self.ensure_target_absent!(target)
      exists = begin
        File.lstat(target)
        true
      rescue Errno::ENOENT
        false
      rescue SystemCallError
        restore_target_inaccessible!
      end
      fail!(76, 'target_exists', 'restore target already exists', 'choose a new isolated target and retry') if exists
    end

    def self.restore_symlink_item!(item, source, target)
      st = begin
        File.lstat(source)
      rescue SystemCallError
        restore_source_changed!
      end
      restore_source_changed! unless st.symlink? && st.uid == item['uid'] && st.gid == item['gid'] &&
        format_mode(st) == item['mode']
      link = begin
        File.readlink(source)
      rescue SystemCallError
        restore_source_changed!
      end
      restore_source_changed! unless link.force_encoding(Encoding::UTF_8) == item['target']
      begin
        File.symlink(item['target'], target)
      rescue SystemCallError
        restore_target_inaccessible!
      end
      true
    end

    def self.restore_copy(manifest, source_root, target_root, evidence, now, free_bytes: nil)
      validate_restore_evidence(manifest, evidence, now)
      total = manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
      if evidence['restore']['required_bytes'] < total
        fail!(76, 'free_space', 'free space', 'measure enough space for the restored content')
      end
      source = File.expand_path(source_root)
      target = File.expand_path(target_root)
      verify_tree(manifest, category_roots(source))
      exists = begin
        File.lstat(target)
        true
      rescue Errno::ENOENT
        false
      rescue SystemCallError
        restore_target_inaccessible!
      end
      if exists
        fail!(76, 'target_exists', 'restore target already exists', 'choose a new isolated target and retry')
      end
      overlap = lambda do |child, parent|
        child == parent || child.start_with?(parent.end_with?('/') ? parent : "#{parent}/")
      end
      if overlap.call(target, source) || overlap.call(source, target)
        fail!(76, 'unsafe_restore', 'restore target overlaps the source', 'choose a separate isolated target')
      end
      parent_st = begin
        File.lstat(File.dirname(target))
      rescue SystemCallError
        nil
      end
      restore_target_inaccessible! unless parent_st && parent_st.directory? && !parent_st.symlink?
      free = free_bytes.nil? ? available_bytes(File.dirname(target)) : free_bytes
      if free < evidence['restore']['required_bytes']
        fail!(76, 'free_space', 'free space', 'free space or choose another target')
      end
      stage = staging_sibling(target)
      renamed = false
      begin
        category_meta = {}
        CATEGORIES.each do |category|
          st = begin
            File.lstat(File.join(source, category))
          rescue SystemCallError
            restore_source_changed!
          end
          restore_source_changed! unless st.directory? && !st.symlink?
          category_meta[category] = { 'mode' => st.mode & 0o7777, 'uid' => st.uid, 'gid' => st.gid }
        end
        CATEGORIES.each do |category|
          begin
            Dir.mkdir(File.join(stage, category), 0o700)
          rescue SystemCallError
            restore_target_inaccessible!
          end
        end
        CATEGORIES.each do |category|
          items = manifest['items'].select { |item| item['category'] == category }
          src_base = File.join(source, category)
          dst_base = File.join(stage, category)
          items.select { |item| item['kind'] == 'dir' }
               .sort_by { |item| [item['name'].count('/'), item['name']] }
               .each do |item|
            st = begin
              File.lstat(File.join(src_base, item['name']))
            rescue SystemCallError
              restore_source_changed!
            end
            unless st.directory? && !st.symlink? && st.uid == item['uid'] && st.gid == item['gid'] &&
                   format_mode(st) == item['mode']
              restore_source_changed!
            end
            begin
              Dir.mkdir(File.join(dst_base, item['name']), 0o700)
            rescue SystemCallError
              restore_target_inaccessible!
            end
          end
          items.each do |item|
            case item['kind']
            when 'file'
              restore_file_item!(item, File.join(src_base, item['name']), File.join(dst_base, item['name']))
            when 'symlink'
              restore_symlink_item!(item, File.join(src_base, item['name']), File.join(dst_base, item['name']))
            end
          end
        end
        target_owner = evidence['restore']['target_owner']
        owner = target_owner ? target_owner.split(':', 2).map { |part| part.to_i } : nil
        restore_owner!(stage, owner[0], owner[1]) if owner
        CATEGORIES.each do |category|
          meta = category_meta[category]
          uid, gid = owner || [meta['uid'], meta['gid']]
          restore_owner!(File.join(stage, category), uid, gid)
        end
        manifest['items'].each do |item|
          uid, gid = owner || [item['uid'], item['gid']]
          restore_owner!(File.join(stage, item['category'], item['name']), uid, gid)
        end
        manifest['items'].each do |item|
          next unless item['kind'] == 'file'
          restore_mode!(File.join(stage, item['category'], item['name']), item['mode'].to_i(8))
        end
        dirs = []
        manifest['items'].each do |item|
          next unless item['kind'] == 'dir'
          dirs << [item['name'].count('/') + 1, File.join(stage, item['category'], item['name']), item['mode'].to_i(8)]
        end
        CATEGORIES.each do |category|
          dirs << [0, File.join(stage, category), category_meta[category]['mode']]
        end
        dirs.sort_by { |depth, path, _mode| [-depth, path] }.each do |_depth, path, mode|
          restore_mode!(path, mode)
        end
        verify_tree(manifest, category_roots(stage), target_owner: target_owner)
        verify_tree(manifest, category_roots(source))
        ensure_target_absent!(target)
        begin
          File.rename(stage, target)
        rescue Errno::EEXIST, Errno::ENOTEMPTY
          fail!(76, 'target_exists', 'restore target already exists', 'choose a new isolated target and retry')
        rescue SystemCallError
          restore_target_inaccessible!
        end
        renamed = true
      ensure
        remove_created_tree(stage) unless renamed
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
        return false unless st.file? && !st.symlink? && st.size == item['bytes']
        UG::Snapshot.digest_file(path).last == item['sha256']
      else
        false
      end
    rescue SystemCallError, Error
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
      category_meta = {}
      CATEGORIES.each do |category|
        st = begin
          File.lstat(File.join(source, category))
        rescue SystemCallError
          restore_source_changed!
        end
        restore_source_changed! unless st.directory? && !st.symlink?
        category_meta[category] = { 'mode' => st.mode & 0o7777, 'uid' => st.uid, 'gid' => st.gid }
      end
      ensure_target_absent!(target)
      ensure_parent_plain!(target)
      stage = staging_sibling(target)
      renamed = false
      begin
        CATEGORIES.each do |category|
          begin
            Dir.mkdir(File.join(stage, category), 0o700)
          rescue SystemCallError
            restore_target_inaccessible!
          end
        end
        items.select { |item| item['kind'] == 'dir' }
             .sort_by { |item| [item['name'].count('/'), item['category'], item['name']] }
             .each do |item|
          begin
            Dir.mkdir(File.join(stage, item['category'], item['name']), 0o700)
          rescue SystemCallError
            restore_target_inaccessible!
          end
        end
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
        CATEGORIES.each do |category|
          meta = category_meta[category]
          restore_owner!(File.join(stage, category), meta['uid'], meta['gid'])
        end
        items.each do |item|
          path = File.join(stage, item['category'], item['name'])
          restore_owner!(path, item['uid'], item['gid'])
        end
        items.each do |item|
          next unless item['kind'] == 'file'
          restore_mode!(File.join(stage, item['category'], item['name']), item['mode'].to_i(8))
        end
        dirs = items.select { |item| item['kind'] == 'dir' }.map do |item|
          [item['name'].count('/') + 1, File.join(stage, item['category'], item['name']), item['mode'].to_i(8)]
        end
        CATEGORIES.each do |category|
          dirs << [0, File.join(stage, category), category_meta[category]['mode']]
        end
        dirs.sort_by { |depth, path, _mode| [-depth, path] }.each do |_depth, path, mode|
          restore_mode!(path, mode)
        end
        restore_content_mismatch! unless account_items_equal?(items, account_items(stage))
        restore_source_changed! unless account_items_equal?(items, account_items(source))
        ensure_target_absent!(target)
        begin
          File.rename(stage, target)
        rescue Errno::EEXIST, Errno::ENOTEMPTY
          fail!(76, 'target_exists', 'restore target already exists', 'choose a new isolated target and retry')
        rescue SystemCallError
          restore_target_inaccessible!
        end
        renamed = true
      ensure
        remove_created_tree(stage) unless renamed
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
        if paths_overlap?(held, old_source) || paths_overlap?(held, fresh) || paths_overlap?(held, target)
          fail!(76, 'unsafe_restore', 'restore target overlaps the source', 'choose a separate isolated target')
        end
        held_exists = path_exists?(held)
        if held_exists
          st = begin
            File.lstat(held)
          rescue SystemCallError
            restore_target_inaccessible!
          end
          fail!(76, 'target_exists', 'restore target already exists', 'choose a new isolated target and retry') unless st.directory? && !st.symlink?
          unless held_preserves_newer?(held, newer_items)
            fail!(76, 'newer_work', 'newer work', 'copy newer work separately before return')
          end
        else
          ensure_parent_plain!(held)
        end
      end
      ensure_target_absent!(target)
      ensure_parent_plain!(target)
      if paths_overlap?(target, old_source) || paths_overlap?(target, fresh) ||
         (held && paths_overlap?(target, held))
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
          fail!(76, 'newer_work', 'newer work', 'copy newer work separately before return')
        end
      rescue StandardError
        remove_created_tree(held) if created_held && path_exists?(held)
        raise
      end
      [has_newer, has_newer && !held.nil?]
    end

    def self.return_account(manifest, source_root, target_root, newer_root, held_root, evidence, now, command)
      has_newer, held_newer = return_copy(manifest, source_root, target_root, newer_root, held_root, evidence, now)
      result = restore_result(manifest, evidence, now)
      result['command'] = command
      result.merge(
        'return_gate' => true,
        'restored_old_copy' => true,
        'old_copy_verified' => true,
        'newer_work' => has_newer,
        'newer_work_present' => has_newer,
        'newer_work_preserved' => has_newer,
        'newer_work_preserved_separately' => has_newer,
        'held_newer_copy' => held_newer,
        'held_copy_verified' => held_newer,
        'newer_source_preserved' => true,
        'no_merge' => true,
        'merged' => false,
        'merge' => false,
        'remove' => false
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
      total = manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
      {
        'format' => FORMAT,
        'program' => 'ug-inventory',
        'command' => 'restore',
        'ok' => true,
        'state' => 'ok',
        'restored' => true,
        'restore_accepted' => true,
        'target_verified' => true,
        'source_preserved' => true,
        'account_restore' => true,
        'archive_restore' => archive,
        'source_kind' => archive ? 'archive' : 'account',
        'preserve' => true,
        'remove' => false,
        'manifest_sha256' => manifest['manifest_sha256'],
        'backup_sha256' => evidence['backup']['sha256'],
        'items' => manifest['items'].length,
        'bytes' => total,
        'inactive_since' => manifest['inactive_since'],
        'hold_until' => manifest['hold_until'],
        'hold_active' => manifest['hold_until'] ? now < manifest['hold_until'] : nil
      }.merge(reauthorization_result_fields(evidence)).merge(newer_work_result_fields(evidence))
    end

    def self.restore(manifest, source_root, target_root, evidence, now, free_bytes: nil)
      restore_copy(manifest, source_root, target_root, evidence, now, free_bytes: free_bytes)
      restore_result(manifest, evidence, now)
    end

    PROGRAM = 'ug-inventory'

    def self.usage!
      raise UG::Error.new(64, 'usage', 'usage: ug-inventory scan|verify|restore|return|retire|space|snapshot|compact|maintenance [options]', 'call it as the message shows')
    end

    def self.positive_int!(value)
      usage! unless value.is_a?(String) && value.match?(/\A\d+\z/)
      number = value.to_i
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
        {
          'data' => File.join(root, 'data'),
          'jobs' => File.join(root, 'jobs'),
          'customizations' => File.join(root, 'customizations')
        }
      elsif explicit.length == 3
        roots = {}
        %w[data jobs customizations].each do |key|
          value = opts[key.to_sym]
          usage! unless value.is_a?(String) && !value.empty?
          roots[key] = value
        end
        roots
      else
        usage!
      end
    end

    def self.main(argv)
      if argv == ['help', 'exits']
        puts File.read(File.expand_path('../core/lib/exit-codes', __dir__))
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
          case arg
          when '--json'
            json_out = true
          when '--prepare', '--request', '--tick', '--install'
            usage! unless command == 'maintenance'
            opts[:action] = arg[2..]
          when /\A(prepare|request|tick|install)\z/
            usage! unless command == 'maintenance' && !opts.key?(:action)
            opts[:action] = arg
          when '--root', '--data', '--jobs', '--customizations', '--source', '--target', '--manifest', '--evidence', '--inactive-since', '--now',
               '--old', '--snapshot', '--previous', '--free-bytes', '--archive', '--action', '--mode', '--old-account', '--final-backup',
               '--newer', '--new', '--current', '--held'
            usage! if args.empty?
            value = args.shift
            case arg
            when '--root' then opts[:root] = value
            when '--data' then opts[:data] = value
            when '--jobs' then opts[:jobs] = value
            when '--customizations' then opts[:customizations] = value
            when '--source' then opts[:source] = value
            when '--target' then opts[:target] = value
            when '--manifest' then opts[:manifest] = value
            when '--evidence' then opts[:evidence] = value
            when '--old' then opts[:old] = value
            when '--snapshot' then opts[:snapshot] = value
            when '--previous' then opts[:previous] = value
            when '--free-bytes' then opts[:free_bytes] = whole_int!(value)
            when '--archive' then opts[:archive] = value
            when '--action', '--mode' then opts[:action] = value
            when '--old-account' then opts[:old_account] = value
            when '--final-backup' then opts[:final_backup] = value
            when '--newer', '--new', '--current' then opts[:newer] = value
            when '--held' then opts[:held] = value
            when '--inactive-since' then inactive_since = positive_int!(value)
            when '--now' then now = positive_int!(value)
            end
          when /\A--(root|data|jobs|customizations|source|target|manifest|evidence|inactive-since|now|old|snapshot|previous|free-bytes|archive|action|mode|old-account|final-backup|newer|new|current|held)=(.*)\z/
            key = Regexp.last_match(1)
            value = Regexp.last_match(2)
            case key
            when 'root' then opts[:root] = value
            when 'data' then opts[:data] = value
            when 'jobs' then opts[:jobs] = value
            when 'customizations' then opts[:customizations] = value
            when 'source' then opts[:source] = value
            when 'target' then opts[:target] = value
            when 'manifest' then opts[:manifest] = value
            when 'evidence' then opts[:evidence] = value
            when 'old' then opts[:old] = value
            when 'snapshot' then opts[:snapshot] = value
            when 'previous' then opts[:previous] = value
            when 'free-bytes' then opts[:free_bytes] = whole_int!(value)
            when 'archive' then opts[:archive] = value
            when 'action', 'mode' then opts[:action] = value
            when 'old-account' then opts[:old_account] = value
            when 'final-backup' then opts[:final_backup] = value
            when 'newer', 'new', 'current' then opts[:newer] = value
            when 'held' then opts[:held] = value
            when 'inactive-since' then inactive_since = positive_int!(value)
            when 'now' then now = positive_int!(value)
            end
          else
            usage!
          end
        end
        result = nil
        case command
        when 'restore'
          usage! if opts.key?(:root) || opts.key?(:data) || opts.key?(:jobs) || opts.key?(:customizations) ||
            inactive_since || opts.key?(:old) || opts.key?(:snapshot) || opts.key?(:previous) ||
            opts.key?(:action) || opts.key?(:old_account) || opts.key?(:final_backup)
          usage! unless opts.key?(:manifest) && opts.key?(:evidence) && opts.key?(:target)
          usage! if opts.key?(:source) == opts.key?(:archive)
          usage! if opts.key?(:archive) && (opts.key?(:newer) || opts.key?(:held))
          usage! if opts.key?(:held) && !opts.key?(:newer)
          usage! if opts.key?(:newer) && opts.key?(:free_bytes)
          usage! unless opts[:target].is_a?(String) && !opts[:target].empty?
          usage! if opts.key?(:source) && !(opts[:source].is_a?(String) && !opts[:source].empty?)
          usage! if opts.key?(:archive) && !(opts[:archive].is_a?(String) && !opts[:archive].empty?)
          usage! if opts.key?(:newer) && !(opts[:newer].is_a?(String) && !opts[:newer].empty?)
          usage! if opts.key?(:held) && !(opts[:held].is_a?(String) && !opts[:held].empty?)
          raw = UG::Transfer.read_json_text(opts[:manifest], 'manifest', 'manifest is missing or not valid', 'run ug-inventory scan first')
          manifest = UG::Transfer.parse_manifest(raw)
          evidence_raw = UG::Transfer.read_json_text(opts[:evidence], 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
          evidence = UG::Transfer.parse_document(evidence_raw, 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
          result = if opts.key?(:newer)
                     UG::Transfer.return_account(manifest, opts[:source], opts[:target], opts[:newer], opts[:held], evidence, now, 'restore')
                   elsif opts.key?(:archive)
                     UG::Transfer.restore_archive(manifest, opts[:archive], opts[:target], evidence, now, free_bytes: opts[:free_bytes])
                   else
                     UG::Transfer.restore(manifest, opts[:source], opts[:target], evidence, now, free_bytes: opts[:free_bytes])
                   end
        when 'return'
          usage! if opts.key?(:root) || opts.key?(:data) || opts.key?(:jobs) || opts.key?(:customizations) ||
            inactive_since || opts.key?(:old) || opts.key?(:snapshot) || opts.key?(:previous) ||
            opts.key?(:free_bytes) || opts.key?(:archive) || opts.key?(:action) ||
            opts.key?(:old_account) || opts.key?(:final_backup)
          usage! unless opts.key?(:manifest) && opts.key?(:evidence) && opts.key?(:source) &&
            opts.key?(:target) && opts.key?(:newer)
          usage! unless [opts[:source], opts[:target], opts[:newer]].all? { |value| value.is_a?(String) && !value.empty? }
          usage! if opts.key?(:held) && !(opts[:held].is_a?(String) && !opts[:held].empty?)
          raw = UG::Transfer.read_json_text(opts[:manifest], 'manifest', 'manifest is missing or not valid', 'run ug-inventory scan first')
          manifest = UG::Transfer.parse_manifest(raw)
          evidence_raw = UG::Transfer.read_json_text(opts[:evidence], 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
          evidence = UG::Transfer.parse_document(evidence_raw, 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
          result = UG::Transfer.return_account(manifest, opts[:source], opts[:target], opts[:newer], opts[:held], evidence, now, 'return')
        when 'space'
          usage! unless opts.key?(:old) && opts.key?(:snapshot)
          usage! if opts.key?(:root) || opts.key?(:data) || opts.key?(:jobs) || opts.key?(:customizations) ||
            opts.key?(:source) || opts.key?(:target) || opts.key?(:manifest) || opts.key?(:evidence) ||
            inactive_since || opts.key?(:previous) || opts.key?(:free_bytes) || opts.key?(:archive) ||
            opts.key?(:action) || opts.key?(:old_account) || opts.key?(:final_backup) ||
            opts.key?(:newer) || opts.key?(:held)
          usage! unless opts[:old].is_a?(String) && !opts[:old].empty? &&
            opts[:snapshot].is_a?(String) && !opts[:snapshot].empty?
          result = UG::Transfer.space_report(opts[:old], opts[:snapshot])
        when 'snapshot'
          previous = opts[:previous] || opts[:snapshot]
          usage! unless opts.key?(:source) && previous && opts.key?(:target)
          usage! if opts.key?(:root) || opts.key?(:data) || opts.key?(:jobs) || opts.key?(:customizations) ||
            opts.key?(:manifest) || opts.key?(:evidence) || inactive_since || opts.key?(:old) ||
            opts.key?(:archive) || opts.key?(:action) ||
            opts.key?(:old_account) || opts.key?(:final_backup) || opts.key?(:newer) || opts.key?(:held)
          usage! unless [opts[:source], previous, opts[:target]].all? { |value| value.is_a?(String) && !value.empty? }
          result = UG::Transfer.snapshot(opts[:source], previous, opts[:target], opts[:free_bytes], now)
        when 'compact'
          usage! unless opts.key?(:manifest) && opts.key?(:evidence) && opts.key?(:source) && opts.key?(:target)
          usage! if opts.key?(:root) || opts.key?(:data) || opts.key?(:jobs) || opts.key?(:customizations) ||
            inactive_since || opts.key?(:old) || opts.key?(:snapshot) || opts.key?(:previous) ||
            opts.key?(:free_bytes) || opts.key?(:archive) || opts.key?(:action) ||
            opts.key?(:old_account) || opts.key?(:final_backup) || opts.key?(:newer) || opts.key?(:held)
          usage! unless [opts[:source], opts[:target]].all? { |value| value.is_a?(String) && !value.empty? }
          raw = UG::Transfer.read_json_text(opts[:manifest], 'manifest', 'manifest is missing or not valid', 'run ug-inventory scan first')
          manifest = UG::Transfer.parse_manifest(raw)
          evidence_raw = UG::Transfer.read_json_text(opts[:evidence], 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
          evidence = UG::Transfer.parse_document(evidence_raw, 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
          result = UG::Transfer.compact(manifest, opts[:source], opts[:target], evidence, now)
        when 'maintenance'
          action = opts[:action] || (opts.key?(:manifest) || opts.key?(:evidence) || opts.key?(:root) ? 'tick' : 'prepare')
          if action == 'install'
            result = UG::Transfer.maintenance_plan(action, now)
          elsif %w[prepare request].include?(action)
            result = UG::Transfer.maintenance_plan(action, now)
          elsif action == 'tick'
            usage! if opts.key?(:source) || opts.key?(:target) || opts.key?(:archive) || opts.key?(:previous) ||
              opts.key?(:old) || opts.key?(:free_bytes) || inactive_since || opts.key?(:newer) || opts.key?(:held)
            usage! unless opts.key?(:manifest) && opts.key?(:evidence)
            roots = roots_for(opts)
            raw = UG::Transfer.read_json_text(opts[:manifest], 'manifest', 'manifest is missing or not valid', 'run ug-inventory scan first')
            manifest = UG::Transfer.parse_manifest(raw)
            evidence_raw = UG::Transfer.read_json_text(opts[:evidence], 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
            evidence = UG::Transfer.parse_document(evidence_raw, 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
            paths = {}
            paths['old_account'] = opts[:old_account] if opts.key?(:old_account)
            paths['final_backup'] = opts[:final_backup] if opts.key?(:final_backup)
            paths['snapshot'] = opts[:snapshot] if opts.key?(:snapshot)
            usage! unless paths.values.all? { |value| value.is_a?(String) && !value.empty? }
            result = UG::Transfer.maintenance_tick(manifest, roots, evidence, paths, now)
          else
            usage!
          end
        else
          usage! if opts.key?(:source) || opts.key?(:target) || opts.key?(:archive) || opts.key?(:old) ||
            opts.key?(:snapshot) || opts.key?(:previous) || opts.key?(:free_bytes) || opts.key?(:action) ||
            opts.key?(:old_account) || opts.key?(:final_backup) || opts.key?(:newer) || opts.key?(:held)
          roots = roots_for(opts)
          if command == 'scan'
            usage! if opts.key?(:manifest) || opts.key?(:evidence)
            result = UG::Transfer.build_manifest(roots, inactive_since: inactive_since, now: now)
          else
            usage! if inactive_since
            usage! unless opts.key?(:manifest) && opts.key?(:evidence)
            raw = UG::Transfer.read_json_text(opts[:manifest], 'manifest', 'manifest is missing or not valid', 'run ug-inventory scan first')
            manifest = UG::Transfer.parse_manifest(raw)
            evidence_raw = UG::Transfer.read_json_text(opts[:evidence], 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
            evidence = UG::Transfer.parse_document(evidence_raw, 'evidence', 'restore evidence is missing or not valid', 'record the isolated restore evidence and retry')
            if command == 'verify'
              UG::Transfer.verify_restore(manifest, roots, evidence, now)
              result = UG::Transfer.verify_result(manifest, evidence)
            else
              result = UG::Transfer.retire_result(manifest, roots, evidence, now)
            end
          end
        end
        if json_out
          puts JSON.generate(result)
        elsif command == 'scan'
          hold = result['hold_active'].nil? ? 'always' : result['hold_active'] ? 'hold' : 'review'
          puts "ug-inventory: #{result['summary']['items']} items; preserve=#{hold}; nothing was changed"
        elsif command == 'verify'
          puts "ug-inventory: restored content matches the manifest; nothing was changed"
        elsif command == 'restore'
          puts "ug-inventory: restored content matches the manifest on the new target; nothing was removed"
        elsif command == 'return'
          puts "ug-inventory: return gate kept restored old copy and held newer copy separate; nothing was removed"
        elsif command == 'space'
          puts "ug-inventory: shared=#{result['shared_bytes']} additional=#{result['additional_bytes']} recoverable=#{result['recoverable_bytes']}; nothing was changed"
        elsif command == 'snapshot'
          puts "ug-inventory: snapshot created and verified; previous snapshot preserved"
        elsif command == 'compact'
          puts "ug-inventory: compact recovery copy created; original kept until independent restore and approval"
        elsif command == 'maintenance'
          puts "ug-inventory: maintenance #{result['action']}; nothing was removed or changed"
        else
          puts "ug-inventory: owner review ready; nothing was removed or changed"
        end
        exit 0
      rescue UG::Error => error
        if json_out
          puts JSON.generate(
            'format' => UG::Transfer::FORMAT, 'program' => PROGRAM, 'command' => command || 'usage',
            'ok' => false, 'code' => error.code, 'id' => error.id, 'text' => error.message,
            'action' => error.action || 'read the reason', 'exit' => error.code
          )
        else
          warn "#{PROGRAM}: #{error.message}; #{error.action || 'read the reason'}"
        end
        exit error.code
      rescue StandardError
        if json_out
          puts JSON.generate(
            'format' => UG::Transfer::FORMAT, 'program' => PROGRAM, 'command' => command || 'usage',
            'ok' => false, 'code' => 70, 'id' => 'crashed',
            'text' => 'the inventory command failed unexpectedly',
            'action' => 'read the log and fix the program', 'exit' => 70
          )
        else
          warn "#{PROGRAM}: the inventory command failed unexpectedly; read the log and fix the program"
        end
        exit 70
      end
    end
  end
end
