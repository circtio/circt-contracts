# frozen_string_literal: true

require 'json'
require 'json-schema'
require 'tmpdir'
require 'circt/components'
require 'circt/test'
require 'circt/sim/rust'

def schema(name)
  JSON.parse(File.read(File.join(__dir__, '..', 'schemas', "#{name}.schema.json")))
end

def check(schema, valid, invalid)
  JSON::Validator.validate!(schema, valid, validate_schema: true)
  invalid.each do |sample|
    raise 'Invalid artifact accepted' if JSON::Validator.validate(schema, sample)
  end
end

counter = JSON.parse(File.read(File.join(__dir__, '../../circt-conformance/counter.json')))
check(schema('counter'), counter, [counter.merge('cases' => []), counter.merge('format' => 'unknown')])

# Use live compiler and model output. Checking a hand-written JSON fixture would
# miss protocol drift between the model builder and external implementations.
design = CIRCT.compile(CIRCT::HDL::HalfAdder, frontend: :ruby)
Dir.mktmpdir do |cache|
  [false, true].each do |debug|
    model = CIRCT::Backends.default.build(design, backend: :interpreter, cache: cache, debug: debug)
    manifest = model.manifest
    check(schema('model'), manifest, [
      manifest.merge('abi' => 0), manifest.merge('file' => '../model.rhdp'),
      manifest.merge('sha256' => 'bad'), manifest.merge('ports' => [{ 'name' => 'a' }])
    ])
    raise 'Missing or unexpected source map' unless manifest.key?('source_sha256') == debug

    plan = CIRCT::Sim::Native::IR::Plan.load(File.binread(model.path), model_id: model.model_id)
    envelope = JSON.parse(File.read(File.join(__dir__, '../runtime-plan.json')))
    magic, version, length, id, digest = plan.bytes.unpack('a4VVH64H64')
    raise 'Invalid runtime header' unless [magic, version] == envelope.values_at('magic', 'version')
    header = envelope.fetch('header_bytes')
    raise 'Wrong plan identity' unless id == model.model_id && length == plan.bytes.bytesize - header
    raise 'Wrong plan digest' unless digest == Digest::SHA256.hexdigest(plan.bytes[0, 44] + plan.bytes[header..])

    next unless debug

    sources = JSON.parse(File.read(File.join(File.dirname(model.path), CIRCT::Model::SOURCE_FILE)))
    check(schema('source-map'), sources, [sources.merge('version' => 0), sources.merge('signals' => [])])
    raise 'Unrelated source map' unless sources.fetch('fingerprint') == Digest::SHA256.hexdigest(design.bytecode)
    raise 'Invalid signal references' unless sources.fetch('signals').values.flatten.all? do |id|
      sources.fetch('operations').key?(id)
    end
    raise 'Missing output origin' if model.origins('sum').empty?
  end
end

# Exercise the exact emitted interfaces and annotation arrays that cross
# batch boundaries. A schema for a complete circuit alone cannot check them.
def check_fragments(batch, expected)
  base = batch.slice('format', 'top')
  modules = batch.fetch('modules')
  dependencies = []
  annotations = []
  pieces = modules.map do |mod|
    fragment = base.merge('fragment' => true, 'dependencies' => dependencies, 'modules' => [mod])
    check(schema('construction-v2'), fragment, [fragment.merge('fragment' => false)])
    result = CIRCT::NativeCore.request('build', fragment)
    dependencies.concat(result.fetch('interfaces'))
    annotations.concat(result.fetch('annotations'))
    result.fetch('body')
  end
  header = base.merge('header' => { 'names' => modules.map { |m| m.fetch('name') }, 'annotations' => annotations })
  check(schema('construction-v2'), header, [header.merge('modules' => modules)])
  start = CIRCT::NativeCore.request('build', header).fetch('header')
  raise 'Fragment output changed the typed circuit' unless start + pieces.join("\n") == expected
end

construction = JSON.parse(File.read(File.join(__dir__, '../../circt-conformance/construction.json')))
raise 'Unknown construction corpus' unless construction.fetch('format') == 'circt.conformance.construction.v2'
construction.fetch('cases').each do |example|
  batch = example.fetch('request')
  check(schema('construction-v2'), batch, [batch.merge('top' => ''), batch.reject { |k, _| k == 'format' }])
  unit = CIRCT::NativeCore.compile(:builder, JSON.generate(batch))
  begin
    raise 'Construction selected the wrong root' unless unit.query('metadata').fetch('top') == batch.fetch('top')
    emitted = CIRCT::NativeCore.request('build', batch)
    raise 'Missing typed construction' unless emitted.fetch('construction') == 'circt.construction.v2'
    check_fragments(batch, emitted.fetch('firrtl'))
    raise 'Compiler did not preserve FIRRTL' unless unit.call('firrtl') == emitted.fetch('firrtl')
    raise 'Unexpected FIRRTL version' unless unit.call('firrtl').start_with?('FIRRTL version 7.0.0')
  ensure
    unit.close
  end
end

# The native compiler and a separate Draft 4 reader must both accept the
# exact same request, including recursive types and conditional writes.
class PacketBuffer < CIRCT::Component
  clocked!
  PAYLOAD = bundle(tag: uint(3), words: vec(2, uint(8)))
  io :up, flipped(decoupled(PAYLOAD))
  io :down, decoupled(PAYLOAD)
  behavior do
    q = instance(:buffer, CIRCT::IP::Queue, type: PAYLOAD, entries: 3, pipe: true)
    q.enq <= up
    down <= q.deq
  end
end

class Coefficients < CIRCT::Component
  clocked!
  input :address, uint(2)
  output :value, sint(8)
  behavior do
    bus = clock_domain(:bus)
    core = bus.rational(:core)
    associate(address, bus)
    associate([clock, reset, value], core)
    image = memory(:lut, sint(8), depth: 4, initial: [0, -128, 51, 127])
    value <= image[unsafe_domain_cast(address, core)]
  end
end

class ExportProbe < CIRCT::Component
  external :Cell, parameters: {VALUE: raw_param("8'ha5"), MASK: (1 << 80) - 1}
  input :sample, sint(8)
end

class LoggedHarness < CIRCT::Test::Harness
  public_module
  input :data, sint(8)
  test do
    simulation_test(:Smoke, max_cycles: 7, inputs: [1, 2, {weight: 1.5, mode: 'fast'}])
    formal_test(:Bounded, bound: 4)
    dedup_group :harness
    width = prop(2) * 4
    prop([4, 8, 16]).contains(width).assert('Unexpected width')
    record = property_object(:sampled, :Sample, width: width, tag: prop('test').concat('-1'), signal: property_path(data))
    property_object(:schema, :Schema, channels: [record])
    d = reg(:last, sint(8), preset: -2)
    d <= data
    instance(:observer, ExportProbe).sample <= d
    stream = sim_log('out-%0d', data)
    stream.printf("sample=%0d\n", d)
    stream.flush
    done <= !init
    success <= true
  end
end

typed_schema = schema('construction-v2')
adder = JSON.parse(File.read(File.join(__dir__, '../../circt-conformance/typed/adder.json')))
batches = [PacketBuffer, Coefficients, LoggedHarness].map { |klass| JSON.parse(JSON.generate(klass.elaborate.native_graph)) }
[adder, *batches].each do |batch|
  check(typed_schema, batch, [batch.merge('format' => 'unknown'), batch.merge('modules' => [])])
  emitted = CIRCT::NativeCore.request('build', batch)
  raise 'Missing typed construction' unless emitted.fetch('construction') == batch.fetch('format')
  firrtl = emitted.fetch('firrtl')
  raise 'Unexpected FIRRTL version' unless firrtl.start_with?('FIRRTL version 7.0.0')
end
from_class = CIRCT.compile(PacketBuffer, frontend: :ruby, top: 'PacketTest')
from_instance = CIRCT.compile(PacketBuffer.new, frontend: :ruby, top: 'PacketTest')
raise 'Typed generator or instance bypassed the same compilation path' unless
  from_class.mlir.include?('hw.module @PacketTest') && from_instance.mlir == from_class.mlir
puts 'Verified native typed construction, counter vectors, manifests, source maps and Rust plans.'
