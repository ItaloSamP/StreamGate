# frozen_string_literal: true

require "pathname"
require "stringio"
require "zip"
require_relative "xlsx_limit_listener"

module SgWorker
  module Processing
    # Checks every part of the archive, whatever its name: Roo matches parts by the end of the name,
    # so the name does not tell which part it will read as a sheet.
    class XlsxArchiveValidator
      # Parts that Roo loads as a tree, and all the parts that are read next to the sheet. They count as such even
      # when they look like a sheet.
      TREE_PART = /(?:styles|workbook|comments\d+).xml\z|\.rels\z/i
      SUPPORT_PART = Regexp.union(TREE_PART, /sharedstrings.xml\z/i)
      # The bytes that libxml2 accepts before the first "<", in any encoding it detects by itself.
      BYTES_BEFORE_XML = "\t\n\r \0\xEF\xBB\xBF\xFE\xFF".b.freeze
      EBCDIC_START = "\x4C\x6F\xA7\x94".b.freeze
      DOCTYPE = /<\0*!\0*D\0*O\0*C\0*T\0*Y\0*P\0*E/n
      # The checks above read bytes, so a part may only declare an encoding in which those bytes mean the same.
      SUPPORTED_ENCODING = /encoding\s*=\s*(["'])UTF-?(?:8|16(?:LE|BE)?)\1/i
      # Bounds the attributes of one tag, which are all read before the listener sees the tag.
      MAX_BYTES_BETWEEN_TAGS = 1 * 1024 * 1024
      # The same names that Roo matches, so that the parts checked are the parts read.
      WORKBOOK_PART = /workbook.xml$/
      WORKBOOK_RELS_PART = /workbook.xml.rels$/
      # The number in these names, read from the downcased name, is bounded like the number of entries.
      NUMBERED_PARTS = [/comments([0-9]+).xml$/, /sheet([0-9]+).xml.rels$/, /drawing([0-9]+).xml.rels$/].freeze
      # A worksheet is referred to by a plain name.
      WORKSHEET_TARGET = %r{\A/?(?:xl/)?worksheets/[A-Za-z0-9_.-]{1,200}\.xml\z}

      def initialize(
        max_rows:, max_cells:, max_columns:, max_entries:, max_expansion_ratio:,
        max_non_sheet_bytes:, max_tree_nodes:
      )
        @max_rows = max_rows
        @max_cells = max_cells
        @max_columns = max_columns
        @max_entries = max_entries
        @max_expansion_ratio = max_expansion_ratio
        @max_non_sheet_bytes = max_non_sheet_bytes
        @max_tree_nodes = max_tree_nodes
      end

      def validate!(raw_content)
        open_archive(raw_content) do |zip_file|
          # Roo goes through every entry, so folder entries count and have their names checked too.
          entries = zip_file.entries
          check_archive_limits!(entries, raw_content.bytesize)
          entries.each do |entry|
            validate_zip_entry!(entry.name)
            validate_part_number!(entry.name)
          end
          validate_entries!(entries.reject(&:directory?), entries.map(&:name).sort)
        end
      end

      private

      def open_archive(raw_content, &block)
        Zip::File.open_buffer(StringIO.new(raw_content), &block)
      rescue Zip::Error, Zlib::Error
        raise SgWorker::FileNotClearedError, "invalid_archive"
      end

      def check_archive_limits!(entries, archive_size)
        raise SgWorker::FileNotClearedError, "zip_too_many_entries" if entries.size > @max_entries
        raise SgWorker::FileNotClearedError, "archive_encrypted" if entries.any?(&:encrypted?)

        expanded_size = entries.sum { |entry| entry.size.to_i }
        Runtime::MalwareScanner.check_size!(expanded_size)
        raise SgWorker::FileNotClearedError, "zip_bomb_suspected" if expanded_size / [archive_size, 1].max > @max_expansion_ratio
      end

      def validate_entries!(entries, names)
        support_bytes = 0
        tree_nodes = 0
        targets = []
        sheet_count = 0
        entries.each do |entry|
          listener = read_part(entry)
          targets.concat(listener.worksheet_targets) if entry.name.match?(WORKBOOK_RELS_PART)
          sheet_count = [sheet_count, listener.sheet_count].max if entry.name.match?(WORKBOOK_PART)
          next if listener.worksheet? && !entry.name.match?(SUPPORT_PART)

          support_bytes += entry.size.to_i
          tree_nodes += listener.node_count if entry.name.match?(TREE_PART)
          next unless support_bytes > @max_non_sheet_bytes || tree_nodes > @max_tree_nodes

          raise SgWorker::ProcessingLimitError, "xlsx_part_size_limit_exceeded"
        end
        validate_worksheets!(targets, sheet_count, names)
      end

      # There are no more sheets than parts, and each worksheet part is referred to once.
      def validate_worksheets!(targets, sheet_count, names)
        unsafe_entry! if [sheet_count, targets.size].max > names.size
        unsafe_entry! unless targets.all? { |target| target.to_s.match?(WORKSHEET_TARGET) }

        parts = targets.filter_map do |target|
          pattern = /#{target}$/
          names.find { |name| "/#{name}".match?(pattern) }
        end
        unsafe_entry! if parts.uniq.size < parts.size
      end

      def validate_part_number!(name)
        downcased = name.downcase
        return if NUMBERED_PARTS.none? { |pattern| downcased[pattern, 1].to_i > @max_entries }

        unsafe_entry!
      end

      def unsafe_entry!
        raise SgWorker::FileNotClearedError, "zip_entry_unsafe"
      end

      def read_part(entry)
        listener = XlsxLimitListener.new(
          max_rows: @max_rows,
          max_cells: @max_cells,
          max_columns: @max_columns,
          max_nodes: entry.name.match?(TREE_PART) ? @max_tree_nodes : Float::INFINITY
        )
        content = read_archive_entry(entry).b
        invalid_xlsx!("unsupported encoding") if content.start_with?(EBCDIC_START)
        return listener unless xml?(content)

        check_tag_size!(content)
        check_encoding!(content)
        invalid_xlsx!("document type not allowed") if content.match?(DOCTYPE)
        # The same parser and the same tolerance to errors that Roo uses, so both see the same elements.
        Nokogiri::XML::SAX::Parser.new(listener).parse_memory(content) { |context| context.recovery = true }
        invalid_xlsx!(listener.first_error) if listener.worksheet? && listener.first_error
        listener
      end

      def xml?(content)
        first_tag = content.index("<")
        return false if first_tag.nil?

        first_tag.zero? || content.byteslice(0, first_tag).count(BYTES_BEFORE_XML) == first_tag
      end

      def check_tag_size!(content)
        position = 0
        while content.bytesize - position > MAX_BYTES_BETWEEN_TAGS
          following = content.rindex("<", position + MAX_BYTES_BETWEEN_TAGS)
          raise SgWorker::ProcessingLimitError, "xlsx_part_size_limit_exceeded" if following <= position

          position = following
        end
      end

      # The declaration ends before the next tag. Without the zero bytes, it reads the same in UTF-16.
      def check_encoding!(content)
        head = content.byteslice(0, 2 * MAX_BYTES_BETWEEN_TAGS).delete("\0")
        start = head.index("<")
        return unless start && head.byteslice(start, 5) == "<?xml"

        declaration = head.byteslice(start...(head.index("<", start + 1) || head.bytesize))
        invalid_xlsx!("unsupported encoding") unless declaration.scan(/encoding/i).size == declaration.scan(SUPPORTED_ENCODING).size
      end

      def read_archive_entry(entry)
        declared_size = entry.size.to_i
        content = entry.get_input_stream.read(declared_size + 1).to_s
        raise SgWorker::FileNotClearedError, "zip_bomb_suspected" if content.bytesize > declared_size

        content
      end

      def validate_zip_entry!(name)
        normalized = name.to_s.tr("\\", "/")
        path = Pathname.new(normalized)
        return unless normalized.start_with?("/") || path.absolute? || normalized.split("/").include?("..")

        unsafe_entry!
      end

      def invalid_xlsx!(reason)
        raise SgWorker::TerminalProcessingError, "invalid_xlsx: #{reason}"
      end
    end
  end
end
