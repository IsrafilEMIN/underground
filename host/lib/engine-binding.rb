module EngineBinding
  class Error < StandardError; end

  OPENCODE_PACKAGE = '@opencode/ai/providers/openai-compatible'.freeze
  DEFAULT_ROOT = '/Library/Underground'.freeze
  ENDPOINT_KEYS = %w[
    base baseurl baseuri url uri endpoint apibase apiurl apiendpoint
    host hostname origin server gateway relay proxy proxies proxyurl
  ].freeze
  HEADER_KEYS = %w[header headers].freeze
  PACKAGE_KEYS = %w[package npm].freeze

  def self.url
    value = fact('engine_url')
    raise Error, 'host/facts has no engine_url' if value.nil? || value.empty?
    unless value.match?(%r{\Ahttp://[A-Za-z0-9][A-Za-z0-9.-]*(?::[0-9]{1,5})?(?:/[A-Za-z0-9._~-]+)*\z})
      raise Error, 'host/facts engine_url is not an exact http endpoint'
    end
    value
  end

  def self.validate!(doc, harness)
    name = case harness.to_s
           when 'omp' then :omp
           when 'opencode' then :opencode
           else raise Error, "unknown engine binding harness #{harness.inspect}"
           end
    raise Error, 'config document must be a mapping' unless doc.is_a?(Hash)
    root = fact('root')
    root = DEFAULT_ROOT if root.nil? || root.empty?
    root = root.sub(%r{/+\z}, '')
    root = '/' if root.empty?
    reject_outside_reserved!(doc, root)
    providers = fetch_key(doc, 'providers')
    return doc if providers.nil?
    raise Error, 'providers must be a mapping' unless providers.is_a?(Hash)
    trusted = url
    providers.each do |id, provider|
      raise Error, "provider #{id} must be a mapping" unless provider.is_a?(Hash)
      endpoint = provider_endpoint(provider, name)
      bound = !reserved_path(provider, root).nil? || (endpoint.is_a?(String) && same_endpoint?(endpoint, trusted))
      next unless bound
      validate_provider!(id.to_s, provider, name, trusted)
    end
    doc
  end

  def self.facts_path
    File.join(File.expand_path('../..', __dir__), 'host', 'facts')
  end

  def self.fact(name)
    File.foreach(facts_path) do |line|
      match = line.chomp.match(/\A#{Regexp.escape(name)}=(.*)\z/)
      return match[1] if match
    end
    nil
  rescue SystemCallError
    nil
  end

  def self.fetch_key(hash, key)
    return hash[key] if hash.key?(key)
    return hash[key.to_sym] if hash.key?(key.to_sym)
    nil
  end

  def self.provider_endpoint(provider, harness)
    value = if harness == :omp
              fetch_key(provider, 'baseUrl')
            else
              settings = fetch_key(provider, 'settings')
              settings.is_a?(Hash) ? fetch_key(settings, 'baseURL') : nil
            end
    value.is_a?(String) ? value : nil
  end

  def self.endpoint_key(value)
    value.is_a?(String) ? value.sub(%r{/+\z}, '') : nil
  end

  def self.same_endpoint?(left, right)
    key = endpoint_key(left)
    !key.nil? && key == endpoint_key(right)
  end

  def self.reserved_key_reference?(value, root)
    value = value.to_s if value.is_a?(Symbol)
    return false unless value.is_a?(String)
    text = value.strip
    return true if text == 'STRATA_API_KEY' || text == 'Bearer STRATA_API_KEY'
    return true if text.match?(/\$\{?STRATA_API_KEY\}?/)
    return true if text.match?(/\{env:\s*STRATA_API_KEY\}/)
    return true if text.match?(/\{file:[^}]*engine-key\}/)
    key_file = root == '/' ? '/engine-key' : "#{root}/engine-key"
    text.include?(key_file) || text.include?('/Library/Underground/engine-key')
  end

  def self.reserved_path(value, root, path = [])
    case value
    when Hash
      value.each do |key, item|
        child = path + [key.to_s]
        return child if reserved_key_reference?(key, root)
        found = reserved_path(item, root, child)
        return found if found
      end
    when Array
      value.each_with_index do |item, index|
        found = reserved_path(item, root, path + [index.to_s])
        return found if found
      end
    else
      return path if reserved_key_reference?(value, root)
    end
    nil
  end

  def self.reject_outside_reserved!(doc, root)
    doc.each_key do |key|
      next if key.to_s == 'providers'
      if reserved_key_reference?(key, root)
        raise Error, "reserved engine key reference at #{key} must stay with the trusted engine provider"
      end
      found = reserved_path(fetch_key(doc, key), root, [key.to_s])
      next if found.nil?
      raise Error, "reserved engine key reference at #{found.join('.')} must stay with the trusted engine provider"
    end
  end

  def self.validate_provider!(id, provider, harness, trusted)
    if harness == :omp
      endpoint = fetch_key(provider, 'baseUrl')
      unless same_endpoint?(endpoint, trusted)
        raise Error, "engine provider #{id} must use trusted endpoint #{trusted}"
      end
      allowed_endpoint = ['baseUrl']
      package_path = nil
    else
      package = fetch_key(provider, 'package')
      unless package.is_a?(String) && package == OPENCODE_PACKAGE
        raise Error, "engine provider #{id} must use the openai-compatible package"
      end
      settings = fetch_key(provider, 'settings')
      endpoint = settings.is_a?(Hash) ? fetch_key(settings, 'baseURL') : nil
      unless same_endpoint?(endpoint, trusted)
        raise Error, "engine provider #{id} must use trusted endpoint #{trusted}"
      end
      allowed_endpoint = ['settings', 'baseURL']
      package_path = ['package']
    end
    check_tree!(id, provider, harness, [], allowed_endpoint, package_path)
  end

  def self.check_tree!(id, value, harness, path, allowed_endpoint, package_path)
    if harness == :opencode && path == ['models'] && value.is_a?(Hash)
      value.each do |model_id, item|
        check_tree!(id, item, harness, path + [model_id.to_s], allowed_endpoint, package_path)
      end
      return
    end
    case value
    when Hash
      value.each do |key, item|
        name = key.to_s
        child = path + [name]
        norm = name.downcase.gsub(/[^a-z0-9]/, '')
        if ENDPOINT_KEYS.include?(norm) && child != allowed_endpoint
          raise Error, "engine provider #{id} must not override endpoint via #{child.join('.')}"
        end
        if HEADER_KEYS.include?(norm)
          raise Error, "engine provider #{id} must not set headers via #{child.join('.')}"
        end
        if PACKAGE_KEYS.include?(norm)
          if package_path && child == package_path && name == 'package'
            unless item.is_a?(String) && item == OPENCODE_PACKAGE
              raise Error, "engine provider #{id} must use the openai-compatible package"
            end
          else
            raise Error, "engine provider #{id} must not redirect package via #{child.join('.')}"
          end
        end
        if norm == 'provider'
          raise Error, "engine provider #{id} must not override provider via #{child.join('.')}"
        end
        if norm == 'api' && !(harness == :omp && child.length == 1)
          raise Error, "engine provider #{id} must not override api via #{child.join('.')}"
        end
        check_tree!(id, item, harness, child, allowed_endpoint, package_path)
      end
    when Array
      value.each_with_index do |item, index|
        check_tree!(id, item, harness, path + [index.to_s], allowed_endpoint, package_path)
      end
    end
  end

  private_class_method :facts_path, :fact, :fetch_key, :provider_endpoint,
                       :endpoint_key, :same_endpoint?, :reserved_key_reference?,
                       :reserved_path, :reject_outside_reserved!,
                       :validate_provider!, :check_tree!
end
