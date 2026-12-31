# frozen_string_literal: true

module SgWorker
  class ProcessingError < StandardError; end
  class TransientProcessingError < ProcessingError; end
  class TerminalProcessingError < ProcessingError; end
  class MalwareDetectedError < TerminalProcessingError; end

  # The message is the error_code recorded on the job.
  class FileNotClearedError < TerminalProcessingError; end

  # The message is the error_code recorded on the job.
  class ProcessingLimitError < TerminalProcessingError; end
end
