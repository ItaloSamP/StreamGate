# frozen_string_literal: true

require "nokogiri"

module SgWorker
  module Processing
    class XlsxLimitListener < Nokogiri::XML::SAX::Document
      MAX_CELL_REF_LENGTH = 32
      CELL_REF_PATTERN = /\A\$?([A-Z]+)\$?(\d+)\z/i

      WORKSHEET_TYPES = %w[
        http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet
        http://purl.oclc.org/ooxml/officeDocument/relationships/worksheet
      ].freeze

      # The target of each relationship of a worksheet, nil when it has none or more than one, and the sheets declared.
      attr_reader :node_count, :first_error, :worksheet_targets, :sheet_count

      def initialize(max_rows:, max_cells:, max_columns:, max_nodes:)
        super()
        @worksheet_targets = []
        @sheet_count = 0
        @max_sheet_rows = max_rows + 1
        @max_cells = max_cells
        @max_columns = max_columns
        @max_nodes = max_nodes
        @node_count = 0
        @row_count = 0
        @cell_count = 0
        @row_column_count = 0
        @hyperlink_cell_count = 0
        @merge_cell_count = 0
      end

      def worksheet?
        @root == "worksheet"
      end

      def error(message)
        @first_error = message.to_s.strip if @first_error.nil?
      end

      # Roo drops the namespaces, so an attribute counts by its local name.
      def start_element_namespace(name, attrs = [], *rest)
        @root ||= name
        @node_count += 1 + attrs.size + rest.last.to_a.size
        raise SgWorker::ProcessingLimitError, "xlsx_part_size_limit_exceeded" if @node_count > @max_nodes

        check_element!(name, attrs)
      end

      private

      def check_element!(name, attrs)
        # <dimension> is not checked: the readers ignore it, and a column formatted as a whole declares the last row of Excel.
        case name
        when "Relationship"
          record_relationship(attrs)
        when "sheet"
          @sheet_count += 1
        when "hyperlink"
          each_value(attrs, "ref") { |ref| check_range_ref!(ref, :hyperlink) }
        when "mergeCell"
          each_value(attrs, "ref") { |ref| check_range_ref!(ref, :merge_cell) }
        when "row"
          record_row!
          each_value(attrs, "r") { |ref| check_row_index!(ref) }
        when "c"
          record_cell!
          each_value(attrs, "r") { |ref| check_cell_reference!(ref) }
        end
      end

      def each_value(attrs, name)
        attrs.each { |attr| yield(attr.value) if attr.localname == name }
      end

      # A type with "&" may be read in another way by the tree parser, so it is kept as a worksheet with no target.
      def record_relationship(attrs)
        types = values(attrs, "Type")
        unclear = types.any? { |type| type.include?("&") }
        return unless unclear || types.intersect?(WORKSHEET_TYPES)

        targets = values(attrs, "Target")
        @worksheet_targets << (!unclear && targets.size == 1 ? targets.first : nil)
      end

      def values(attrs, name)
        attrs.filter_map { |attr| attr.value if attr.localname == name }
      end

      def record_row!
        @row_count += 1
        raise SgWorker::ProcessingLimitError, "row_limit_exceeded" if @row_count > @max_sheet_rows

        @row_column_count = 0
      end

      def record_cell!
        @cell_count += 1
        raise SgWorker::ProcessingLimitError, "cell_limit_exceeded" if @cell_count > @max_cells

        @row_column_count += 1
        raise SgWorker::ProcessingLimitError, "column_limit_exceeded" if @row_column_count > @max_columns
      end

      def check_range_ref!(ref, kind)
        return if ref.nil? || ref.empty?

        ref.to_s.strip.split(/\s+/).each do |range|
          add_range_cells!(kind, range_area!(range))
        end
      end

      def range_area!(range)
        coords = range.split(":", 2).filter_map do |part|
          check_cell_reference!(part)
          parse_cell_reference(part)
        end
        return 0 if coords.empty?
        return 1 if coords.size == 1

        ((coords[1][0] - coords[0][0]).abs + 1) * ((coords[1][1] - coords[0][1]).abs + 1)
      end

      def add_range_cells!(kind, area)
        if kind == :hyperlink
          @hyperlink_cell_count += area
          raise SgWorker::ProcessingLimitError, "cell_limit_exceeded" if @hyperlink_cell_count > @max_cells
        else
          @merge_cell_count += area
          raise SgWorker::ProcessingLimitError, "cell_limit_exceeded" if @merge_cell_count > @max_cells
        end
      end

      def check_row_index!(row_ref)
        return if row_ref.nil? || row_ref.empty?

        row_number = row_ref.to_i
        raise SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds" if row_number > @max_sheet_rows
      end

      def check_cell_reference!(reference)
        coords = parse_cell_reference(reference)
        return unless coords

        column, row = coords
        return unless column > @max_columns || row > @max_sheet_rows

        raise SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds"
      end

      def parse_cell_reference(reference)
        return if reference.nil? || reference.empty?

        raise SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds" if reference.size > MAX_CELL_REF_LENGTH

        match = CELL_REF_PATTERN.match(reference.to_s.strip)
        return unless match

        [column_number(match[1].upcase), match[2].to_i]
      end

      def column_number(letters)
        letters.each_byte.reduce(0) { |sum, byte| sum * 26 + byte - 64 }
      end
    end
  end
end
