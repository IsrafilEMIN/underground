module UG
  class Transaction
    Step = Struct.new(:phase, :run, :undo, :finish, :priority)

    attr_reader :journal

    def initialize(journal: nil, write: nil, advance: nil, clear: nil, undo_order: :forward)
      @journal = journal
      @write = write
      @advance = advance || (write && ->(doc, phase) { doc['phase'] = phase; write.call(doc) })
      @clear = clear
      @undo_order = undo_order
      @steps = []
      @done = []
    end

    def step(phase = nil, run: nil, undo: nil, finish: nil, priority: nil)
      @steps << Step.new(phase, run, undo, finish, priority)
      self
    end

    def write_initial!
      @write.call(@journal) if @journal && @write
      self
    end

    def run!
      @steps.each do |step|
        @advance.call(@journal, step.phase) if step.phase && @journal && @advance
        result = step.run&.call(self)
        @done << step unless result == :skip
      end
      self
    end

    def undo!(all: false, clear: false, fail_fast: false)
      steps = all ? @steps : @done
      ordered = @undo_order == :reverse ? steps.reverse : order_steps(steps)
      failures = []
      ordered.each do |step|
        next unless step.undo
        begin
          step.undo.call(self)
        rescue StandardError => error
          failures << error
          break if fail_fast
        end
      end
      if clear && @clear && failures.empty?
        begin
          @clear.call
        rescue StandardError => error
          failures << error
        end
      end
      failures
    end

    def done?(phase)
      @done.any? { |step| step.phase == phase }
    end

    def finish!
      @steps.each { |step| step.finish&.call(self) }
      @clear&.call
      self
    end

    private

    def order_steps(steps)
      steps.each_with_index.sort_by do |step, index|
        [step.priority.nil? ? 1_000 + index : step.priority, index]
      end.map(&:first)
    end
  end
end
