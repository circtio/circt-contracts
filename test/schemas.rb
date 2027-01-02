# frozen_string_literal: true

# Validate the contracts without loading the compiler or a sibling checkout.
# The integration test in artifacts.rb additionally checks live compiler output.
require 'json'
require 'json-schema'

def validate(name, valid, *invalid)
  path = File.expand_path("../schemas/#{name}.schema.json", __dir__)
  schema = JSON.parse(File.read(path))
  JSON::Validator.validate!(schema, valid, validate_schema: true)
  invalid.each do |sample|
    raise "#{name} accepted #{sample.inspect}" if JSON::Validator.validate(schema, sample)
  end
end

counter = { 'format' => 'circt.conformance.counter.v1', 'cases' => [{ 'bits' => 1, 'counts' => [1, 0] }] }
validate('counter', counter, counter.merge('format' => 'unknown'), counter.merge('cases' => []),
         counter.merge('cases' => [{ 'bits' => 0, 'counts' => [0] }]))

digest = 'a' * 64
port = { 'name' => 'q', 'direction' => 'out', 'type' => 'i8', 'width' => 8 }
manifest = {
  'abi' => 1, 'backend' => 'interpreter', 'target' => 'wasm32-unknown-unknown', 'circt' => 'firtool-1.162.0',
  'profile' => 'hw-comb-seq-1', 'top' => 'Reg8', 'ports' => [port], 'capabilities' => ['signals'],
  'tools' => {}, 'options' => {}, 'file' => 'model.rhdp', 'model_id' => digest, 'fingerprint' => digest,
  'mlir_sha256' => digest, 'sha256' => digest, 'manifest_sha256' => digest
}
validate('model', manifest, manifest.merge('file' => '../model.rhdp'), manifest.merge('source_sha256' => 'bad'),
         manifest.merge('ports' => [port.merge('width' => 0)]), manifest.reject { |key, _| key == 'abi' })

operation = { 'kind' => 'seq.compreg', 'operands' => [1, 0], 'results' => [[2, 'i8', 8]],
              'origins' => [{ 'file' => 'reg.sv', 'line' => 4, 'column' => 5 }] }
map = { 'version' => 1, 'fingerprint' => digest, 'top' => 'Reg8', 'files' => { 'reg.sv' => digest },
        'operations' => { 'reg' => operation }, 'signals' => { 'q' => ['reg'] } }
validate('source-map', map, map.merge('signals' => { 'q' => [0] }),
         map.merge('operations' => { 'reg' => operation.merge('results' => [[2, 'i8']]) }))

plan = JSON.parse(File.read(File.expand_path('../runtime-plan.json', __dir__)))
raise 'Unexpected plan envelope' unless plan.values_at('magic', 'version', 'endianness') == ['RHDP', 1, 'little']

offset = 0
fields = plan.fetch('layout').map do |field|
  raise "Wrong field offset at #{field.inspect}" unless field.fetch('offset') == offset

  offset += field.fetch('bytes')
  [field.fetch('field'), field.fetch('bytes')]
end
expected = [['magic', 4], ['version', 4], ['payload_length', 4], ['model_id', 32],
            ['sha256_of_first_44_bytes_and_payload', 32]]
raise 'Wrong header layout' unless fields == expected && plan.fetch('header_bytes') == offset
raise 'Wrong plan size limit' unless plan.fetch('max_payload_bytes') == 512 * 1024 * 1024

validate('events', [{ 'poke' => ['d', 42] }, 'evaluate', { 'peek' => 'q' }, { 'step' => ['clk'] }],
         [{ 'step' => [] }], [{ 'poke' => ['d'] }], ['unsupported'])
# Every typed input carries an explicit version and module-local item IDs.
typed = {
  'format' => 'circt.construction.v2', 'top' => 'Widths',
  'modules' => [{
    'name' => 'Widths',
    'items' => [
      {'op' => 'input', 'name' => 'a', 'type' => {'kind' => 'uint', 'width' => 8}},
      {'op' => 'output', 'name' => 'q', 'type' => {'kind' => 'uint'}},
      {'op' => 'prim', 'name' => 'add', 'args' => [0, 0], 'loc' => ['adder.rb', 9]}
    ],
    'body' => [{'op' => 'connect', 'dst' => 1, 'src' => 2}]
  }]
}
invalid = [
  ['items', 0, 'name', 'unsafe name'], ['items', 0, 'type', {'kind' => 'sint', 'width' => 0}],
  ['items', 1, 'type', {'kind' => 'unknown'}], ['items', 2, 'args', [-1, 0]],
  ['items', 2, 'name', 'custom'], ['items', 2, 'loc', ['bad]', 0]],
  ['body', 0, 'dst', -1], ['body', 0, 'text', 'unsupported'], ['body', 0, 'op', 'unknown']
].map do |part, idx, key, value|
  malformed = JSON.parse(JSON.generate(typed))
  malformed.fetch('modules').first.fetch(part).fetch(idx)[key] = value
  malformed
end
validate('construction-v2', typed, typed.merge('format' => 'unsupported'), *invalid,
         typed.reject { |k, _| k == 'format' }, typed.merge('modules' => []),
         typed.merge('modules' => [{ 'name' => 'Widths', 'ports' => [], 'exprs' => [] }]))
# Identifiers can contain an internal dollar sign. Selector
# names also accept leading digits or a leading dollar sign.
normalized = JSON.parse(JSON.generate(typed))
mod = normalized.fetch('modules').first
mod['annotations'] = [{ 'kind' => 'parameter', 'name' => 'WIDTH', 'value' => '8' }]
mod['items'][0]['name'] = 'data$in'
mod['items'][2]['name'] = 'dshlw'
mod['items'] << {
  'op' => 'input', 'name' => 'io', 'type' => {
    'kind' => 'bundle', 'fields' => %w[9 flip $ready].map do |key|
      { 'name' => key, 'type' => { 'kind' => 'bool' } }
    end
  }
}
mod['items'] << { 'op' => 'field', 'name' => '$ready', 'arg' => 3 }
bad = ['unsafe name', ''].map do |name|
  copy = JSON.parse(JSON.generate(normalized))
  copy['modules'][0]['items'][4]['name'] = name
  copy
end
bad_node = JSON.parse(JSON.generate(normalized))
bad_node['modules'][0]['items'][4]['op'] = 'node'
validate('construction-v2', normalized, bad_node, *bad)
mod['annotations'] << { 'kind' => 'latch', 'signal' => 'q' }
mod['items'] << { 'op' => 'instance', 'name' => 'child', 'module' => 'Imported', 'parameters' => { 'W' => '8' } }
missing = JSON.parse(JSON.generate(normalized))
missing['modules'][0]['annotations'].last.delete('signal')
number = JSON.parse(JSON.generate(normalized))
number['modules'][0]['items'].last['parameters']['W'] = 8
validate('construction-v2', normalized, missing, number)

bundle = { 'kind' => 'bundle', 'fields' => [{ 'name' => 'd', 'type' => { 'kind' => 'bool' }, 'flip' => true }] }
dependency = { 'name' => 'Leaf', 'type' => bundle }
fragment = typed.merge('fragment' => true, 'dependencies' => [dependency])
validate('construction-v2', fragment, fragment.merge('fragment' => false), fragment.merge('modules' => []),
         fragment.merge('dependencies' => [dependency.merge('type' => { 'kind' => 'bool' })]),
         fragment.merge('layers' => [{ 'name' => 'Trace', 'style' => 'inline' }]))
annotation = { 'class' => 'firrtl.transforms.DontTouchAnnotation', 'target' => '~Widths|Widths>q' }
fields = { 'names' => ['Widths'], 'annotations' => [annotation] }
header = typed.reject { |k, _| k == 'modules' }.merge('header' => fields)
validate('construction-v2', header, header.merge('fragment' => true), typed.merge('header' => fields),
         header.merge('header' => fields.merge('names' => %w[Widths Widths])),
         header.merge('header' => fields.merge('annotations' => [annotation.merge('class' => 'Unknown')])))

puts 'Validated all five schemas and the Rust execution plan envelope.'
