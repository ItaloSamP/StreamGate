# frozen_string_literal: true

require "json"
require "time"
require "uri"
require "yaml"

# Contrato da v2. Só biblioteca padrão, para rodar igual na CI, no contêiner e nos testes da API:
#
#   require "/packages/contracts/lib/streamgate_contract"
#   StreamgateContract.new.response_errors("GET", "/files/fil_2f8a91", 200, response.parsed_body) # => []
#
# Palavra-chave de schema que o validador não conhece é erro: nada passa sem conferência.
class StreamgateContract
  ROOT = File.expand_path("..", __dir__)
  METHODS = %w[get put post patch delete].freeze
  ANNOTATIONS = %w[description example default].freeze
  KEYWORDS = %w[$ref type nullable enum required properties additionalProperties items minItems maxItems
                uniqueItems minLength maxLength pattern minimum maximum format allOf].freeze
  ROLES = %w[operator reviewer admin owner].freeze
  FORMATS = %w[date-time password].freeze

  class BrokenReference < StandardError; end

  # Nó do documento e o arquivo onde ele está, para resolver as referências relativas dele.
  Node = Struct.new(:value, :file) do
    def [](key) = Node.new(value[key], file)
    def key?(key) = value.is_a?(Hash) && value.key?(key)
    def each_pair = value.each_pair.map { |key, child| [ key, Node.new(child, file) ] }
  end

  attr_reader :actions

  def initialize(openapi: File.join(ROOT, "openapi/openapi.yaml"), actions: File.join(ROOT, "audit/actions.yaml"),
                 errors: File.join(ROOT, "openapi/components/errors.yaml"))
    @files = {}
    @openapi = Node.new(load_file(openapi), openapi)
    @actions = load_file(actions)
    @codes = load_file(errors).fetch("codes")
  end

  # Rotas da v2: as que a raiz referencia em paths/*.yaml. As da v1 estão escritas na própria raiz.
  def paths
    @paths ||= @openapi["paths"].each_pair.select { |_, item| item.key?("$ref") }.to_h { |path, item| [ path, resolve(item) ] }
  end

  def operations
    paths.flat_map do |path, item|
      METHODS.select { |method| item.key?(method) }.map { |method| [ method, path, item[method] ] }
    end
  end

  # Confere uma resposta real. Devolve a lista de divergências; vazia quer dizer igual ao contrato.
  def response_errors(method, path, status, body)
    operation = find_operation(method, path)
    return [ "#{method} #{path}: rota fora do contrato" ] unless operation

    responses = operation["responses"]
    return [ "#{method} #{path}: status #{status} fora do contrato" ] unless responses.key?(status.to_s)

    response = resolve(responses[status.to_s])
    unless response.key?("content")
      return body.nil? || body == "" ? [] : [ "#{method} #{path}: #{status} não tem corpo" ]
    end

    media = response["content"].each_pair.first.last
    value_errors(media["schema"], body, "corpo") + code_errors(response, status, body)
  end

  # Confere o contrato consigo mesmo: referências, exemplos, erros, acesso e trilha.
  def errors
    reference_errors + (reference_errors.empty? ? operations.flat_map { |entry| operation_errors(*entry) } + duplicate_ids + action_errors : [])
  end

  def reference_errors
    @reference_errors ||= begin
      seen = {}
      @openapi.each_pair.flat_map { |key, child| scan_references(child, key, seen) }
    end
  end

  def action_errors
    list = actions.fetch("actions")
    keys = list.map { |action| action["key"] }
    groups = actions.fetch("groups").keys
    filters = actions.fetch("filters")
    found = keys.tally.select { |_, count| count > 1 }.keys.map { |key| "actions.yaml: ação duplicada #{key}" }
    list.each do |action|
      where = "actions.yaml: #{action['key']}"
      found << "#{where}: chave fora do formato objeto.verbo" unless action["key"].to_s.match?(/\A[a-z_]+\.[a-z_]+\z/)
      found << "#{where}: sem rótulo" if action["label"].to_s.strip.empty?
      found << "#{where}: grupo desconhecido" unless groups.include?(action["group"])
      found << "#{where}: módulo dono desconhecido" unless actions.fetch("modules").include?(action["module"])
      found << "#{where}: autor desconhecido" unless %w[member system any].include?(action["actor"])
    end
    filters.each { |name, filter| (filter["actions"] - keys).each { |key| found << "actions.yaml: filtro #{name} cita #{key}, que não existe" } }
    found + audit_enum_errors("AuditAction", keys) + audit_enum_errors("AuditKind", groups + filters.keys + keys)
  end

  # Divergências de um valor contra um schema (subconjunto do OpenAPI 3.0 usado aqui).
  def value_errors(schema, value, at)
    return value_errors(resolve(schema), value, at) if schema.key?("$ref")

    rules = schema.value
    unknown = rules.keys - KEYWORDS - ANNOTATIONS
    return [ "#{at}: palavra-chave sem suporte #{unknown.join(', ')}" ] unless unknown.empty?
    return rules["nullable"] ? [] : [ "#{at}: não pode ser null" ] if value.nil?

    found = (rules["allOf"] || []).flat_map { |part| value_errors(Node.new(part, schema.file), value, at) }
    return found unless rules["type"]
    return [ "#{at}: esperado #{rules['type']}, veio #{value.class}" ] unless type?(rules["type"], value)

    found << "#{at}: #{value.inspect} fora da lista" if rules["enum"] && !rules["enum"].include?(value)
    found + case value
            when Hash then object_errors(schema, value, at)
            when Array then array_errors(schema, value, at)
            when String then string_errors(rules, value, at)
            when Numeric then range_errors(rules, value, at, "minimum", "maximum")
            else []
            end
  end

  private

  def load_file(file)
    @files[file] ||= YAML.safe_load(File.read(file, encoding: "UTF-8"))
  rescue Errno::ENOENT
    raise BrokenReference, "arquivo inexistente #{File.basename(file)}"
  end

  def resolve(node)
    hops = 0
    while node.key?("$ref")
      raise BrokenReference, "referência circular" if (hops += 1) > 20

      file, pointer = node.value["$ref"].split("#", 2)
      target = file.empty? ? node.file : File.expand_path(file, File.dirname(node.file))
      value = pointer.to_s.split("/").drop(1).reduce(load_file(target)) do |current, part|
        name = URI.decode_uri_component(part).gsub("~1", "/").gsub("~0", "~")
        raise BrokenReference, node.value["$ref"] unless current.is_a?(Hash) && current.key?(name)

        current[name]
      end
      node = Node.new(value, target)
    end
    node
  end

  # Segue cada referência uma vez, também dentro dos arquivos referenciados.
  def scan_references(node, at, seen)
    case node.value
    when Array
      node.value.each_with_index.flat_map { |child, index| scan_references(Node.new(child, node.file), "#{at}/#{index}", seen) }
    when Hash
      return node.each_pair.flat_map { |key, child| scan_references(child, "#{at}/#{key}", seen) } unless node.value["$ref"].is_a?(String)

      begin
        target = resolve(node)
      rescue BrokenReference => error
        return [ "#{File.basename(node.file)} #{at}: referência quebrada (#{error.message})" ]
      end
      return [] if seen[target.value.object_id]

      seen[target.value.object_id] = true
      scan_references(target, at, seen)
    else []
    end
  end

  def find_operation(method, path)
    name = method.to_s.downcase
    wanted = path.sub(%r{\A/api/v1(?=/)}, "").split("?").first
    match = paths.keys.sort_by { |template| template.count("{") }.find do |template|
      paths[template].key?(name) && wanted.match?(/\A#{template.split(/\{[^}]+\}/, -1).map { |part| Regexp.escape(part) }.join('[^/]+')}\z/)
    end
    match && paths[match][name]
  end

  def operation_errors(method, path, operation)
    at = "#{method.upcase} #{path}"
    responses = operation["responses"].each_pair.to_h.transform_values { |response| resolve(response) }
    access_errors(at, method, path, operation, responses.keys) +
      example_errors(at, operation, responses) +
      responses.select { |status, _| status.to_i >= 400 }.flat_map { |status, response| error_response_errors("#{at} #{status}", status, response) }
  end

  def access_errors(at, method, path, operation, statuses)
    access = operation.value["x-access"] || {}
    required = []
    required += %w[401 403] unless access["who"] == "public"
    required << "404" if path.include?("{")
    required << "409" unless method == "get"
    required << "422" if operation.value.dig("requestBody", "required")
    found = (required - statuses).map { |status| "#{at}: falta a resposta #{status}" }
    found << "#{at}: falta resposta de sucesso" unless statuses.any? { |status| status.start_with?("2") }
    found << "#{at}: x-access.who inválido" unless %w[public session principal].include?(access["who"])
    found << "#{at}: x-access.role inválido" unless access["who"] == "public" || ROLES.include?(access["role"])
    found << "#{at}: x-access.scope só vale para principal" unless access["scope"].nil? == (access["who"] != "principal")
    scopes = resolve(Node.new({ "$ref" => "components/common.yaml#/schemas/Scope" }, @openapi.file)).value["enum"]
    found << "#{at}: escopo desconhecido" unless (Array(access["scope"]) - scopes).empty?
    found << "#{at}: falta x-audit (null se não gera registro)" unless operation.key?("x-audit")
    audit = operation.value["x-audit"]
    found << "#{at}: x-audit #{audit} não está em actions.yaml" if audit && actions["actions"].none? { |action| action["key"] == audit }
    if method != "get"
      headers = (operation.value["parameters"] || []).map { |parameter| resolve(Node.new(parameter, operation.file)).value["name"] }
      found << "#{at}: mutação sem Idempotency-Key" unless headers.include?("Idempotency-Key")
      found << "#{at}: mutação sem X-CSRF-Token" unless access["who"] == "public" || headers.include?("X-CSRF-Token")
    end
    found
  end

  def example_errors(at, operation, responses)
    bodies = responses.map { |status, response| [ "#{at} #{status}", response ] }
    bodies << [ "#{at} corpo do pedido", operation["requestBody"] ] if operation.key?("requestBody")
    bodies.flat_map do |where, body|
      next [] unless body.key?("content")

      body["content"].each_pair.flat_map do |_, media|
        next [ "#{where}: sem exemplo" ] unless media.key?("example")

        closed_errors(media["schema"], where) + value_errors(media["schema"], media.value["example"], where)
      end
    end
  end

  # Todo objeto declara additionalProperties: campo a mais numa resposta é divergência, não detalhe.
  def closed_errors(schema, at, seen = {})
    schema = resolve(schema)
    return [] if seen[schema.value.object_id]

    seen[schema.value.object_id] = true
    found = schema.value["type"] == "object" && !schema.key?("additionalProperties") ? [ "#{at}: objeto aberto" ] : []
    children = schema.key?("properties") ? schema["properties"].each_pair.map { |name, child| [ "#{at}.#{name}", child ] } : []
    children << [ "#{at}[]", schema["items"] ] if schema.key?("items")
    (schema.value["allOf"] || []).each { |part| children << [ at, Node.new(part, schema.file) ] }
    found + children.flat_map { |where, child| closed_errors(child, where, seen) }
  end

  def error_response_errors(at, status, response)
    codes = Array(response.value["x-error-codes"])
    found = codes.empty? ? [ "#{at}: sem x-error-codes" ] : []
    codes.each do |code|
      entry = @codes[code]
      found << "#{at}: código #{code} não está em errors.yaml" unless entry
      found << "#{at}: código #{code} é do status #{entry['status']}" if entry && entry["status"] != status.to_i
    end
    found + code_errors(response, status, response.value.dig("content", "application/json", "example")).map { |error| "#{at}: #{error}" }
  end

  def code_errors(response, status, body)
    return [] if status.to_i < 400

    code = body.dig("error", "code") if body.is_a?(Hash) && body["error"].is_a?(Hash)
    Array(response.value["x-error-codes"]).include?(code) ? [] : [ "corpo.error.code: #{code.inspect} fora de x-error-codes" ]
  end

  def duplicate_ids
    ids = @openapi["paths"].each_pair.flat_map do |_, item|
      item = resolve(item)
      METHODS.filter_map { |method| item.value.dig(method, "operationId") }
    end
    ids.tally.select { |_, count| count > 1 }.keys.map { |id| "operationId duplicado #{id}" }
  end

  def audit_enum_errors(name, expected)
    schema = resolve(Node.new({ "$ref" => "paths/audit.yaml#/schemas/#{name}" }, @openapi.file))
    difference = (schema.value["enum"] - expected) | (expected - schema.value["enum"])
    difference.map { |key| "#{name}: #{key} difere de actions.yaml" }
  end

  def type?(type, value)
    case type
    when "object" then value.is_a?(Hash)
    when "array" then value.is_a?(Array)
    when "string" then value.is_a?(String)
    when "integer" then value.is_a?(Integer)
    when "number" then value.is_a?(Numeric)
    when "boolean" then [ true, false ].include?(value)
    end
  end

  def object_errors(schema, value, at)
    properties = schema.value["properties"] || {}
    extra = schema.value["additionalProperties"]
    found = (Array(schema.value["required"]) - value.keys).map { |name| "#{at}.#{name}: falta" }
    value.each do |name, child|
      if properties.key?(name)
        found.concat(value_errors(schema["properties"][name], child, "#{at}.#{name}"))
      elsif extra == false
        found << "#{at}.#{name}: campo fora do contrato"
      elsif extra.is_a?(Hash)
        found.concat(value_errors(schema["additionalProperties"], child, "#{at}.#{name}"))
      end
    end
    found
  end

  def array_errors(schema, value, at)
    rules = schema.value
    found = range_errors(rules, value.size, at, "minItems", "maxItems")
    found << "#{at}: itens repetidos" if rules["uniqueItems"] && value.uniq.size != value.size
    return found unless rules["items"]

    found + value.each_with_index.flat_map { |item, index| value_errors(schema["items"], item, "#{at}[#{index}]") }
  end

  def string_errors(rules, value, at)
    found = range_errors(rules, value.length, at, "minLength", "maxLength")
    found << "#{at}: fora do padrão #{rules['pattern']}" if rules["pattern"] && !value.match?(whole_text_pattern(rules["pattern"]))
    found << "#{at}: formato sem suporte #{rules['format']}" if rules["format"] && !FORMATS.include?(rules["format"])
    found << "#{at}: data e hora inválida" if rules["format"] == "date-time" && !date_time?(value)
    found
  end

  # No JSON Schema, ^ e $ são o começo e o fim do texto; em Ruby, de cada linha.
  def whole_text_pattern(pattern)
    anchors = { "^" => "\\A", "$" => "\\z" }
    Regexp.new(pattern.gsub(/\\.|\[(?:\\.|[^\]\\])*\]|[\^$]/) { |token| anchors.fetch(token, token) })
  end

  def date_time?(value)
    Time.iso8601(value) && true
  rescue ArgumentError
    false
  end

  def range_errors(rules, value, at, minimum, maximum)
    found = []
    found << "#{at}: abaixo de #{minimum} #{rules[minimum]}" if rules[minimum] && value < rules[minimum]
    found << "#{at}: acima de #{maximum} #{rules[maximum]}" if rules[maximum] && value > rules[maximum]
    found
  end
end
