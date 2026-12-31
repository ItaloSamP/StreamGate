# frozen_string_literal: true

require "nokogiri"

module SgWorker
  module Processing
    # The texts that the cells of a workbook share, read in one pass. Rich text becomes plain text.
    class XlsxSharedStrings < Nokogiri::XML::SAX::Document
      PART = /sharedstrings.xml\z/i
      TEXT_PATHS = [%w[sst si t], %w[sst si r t]].freeze
      CARRIAGE_RETURN = "_x000D_"

      def self.read(zip)
        entry = zip.entries.find { |candidate| candidate.name.match?(PART) }
        return [] if entry.nil?

        document = new
        Nokogiri::XML::SAX::Parser.new(document).parse_memory(entry.get_input_stream.read)
        document.strings
      end

      attr_reader :strings

      def initialize
        super
        @strings = []
        @path = []
      end

      def start_element_namespace(name, *)
        @path << name
        @strings << +"" if @path == %w[sst si]
        @reading = TEXT_PATHS.include?(@path)
      end

      def characters(text)
        @strings.last << text if @reading
      end
      alias cdata_block characters

      def end_element_namespace(*)
        @strings.last.gsub!(CARRIAGE_RETURN, "\n") if @path == %w[sst si]
        @path.pop
        @reading = false
      end
    end
  end
end
