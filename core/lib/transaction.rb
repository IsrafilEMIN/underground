module UG
  class Transaction
    Step = Struct.new(:phase, :run, :undo, :priority)
    attr_reader :done

    def initialize(journal: nil, write: nil, advance: nil, clear: nil, undo_order: :forward)
      @journal, @write, @clear, @undo_order = journal, write, clear, undo_order
      @advance = advance || (write && ->(doc, phase) { doc['phase'] = phase; write.call(doc) })
      @steps, @done = [], []
    end

    def step(phase = nil, run: nil, undo: nil, priority: nil)
      @steps << Step.new(phase, run, undo, priority)
    end

    def write_initial!
      @write.call(@journal) if @journal && @write
    end

    def run!
      @steps.each do |step|
        @advance.call(@journal, step.phase) if step.phase && @journal && @advance
        @done << step unless step.run&.call(self) == :skip
      end
    end

    def undo!(all: false, clear: false, fail_fast: false)
      failures = []
      steps = all ? @steps : @done
      steps = @undo_order == :reverse ? steps.reverse :
        steps.each_with_index.sort_by { |step, index| [step.priority || (1_000 + index), index] }.map(&:first)
      steps.each do |step|
        next unless step.undo
        step.undo.call(self)
      rescue StandardError => error
        failures << error
        break if fail_fast
      end
      return failures unless clear && @clear && failures.empty?
      @clear.call
      failures
    rescue StandardError => error
      failures << error
      failures
    end
  end
end
