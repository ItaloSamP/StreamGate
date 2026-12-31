# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "zip"

RSpec.describe SgWorker::Processing::CsvZipParser do
  subject(:parser) { described_class.new }

  it "parses csv and classifies empty rows as invalid" do
    csv = "name,cpf\nAlice,123\n,\nBob,456\n"

    result = parser.parse(content_type: "text/csv", raw_content: csv)

    expect(result.input_rows).to eq(3)
    expect(result.valid_rows).to eq(2)
    expect(result.invalid_rows).to eq(1)
    expect(result.invalid_records.first[:code]).to eq("empty_row")
  end

  it "parses first csv entry from zip payload" do
    io = StringIO.new
    Zip::OutputStream.write_buffer(io) do |zip|
      zip.put_next_entry("batch.csv")
      zip.write("name,cpf\nAlice,123\n")
    end
    io.rewind

    result = parser.parse(content_type: "application/zip", raw_content: io.read)

    expect(result.input_rows).to eq(1)
    expect(result.valid_rows).to eq(1)
    expect(result.invalid_rows).to eq(0)
  end

  it "reads accented csv from a zip, with or without a byte order mark" do
    ["", "\uFEFF"].each do |mark|
      result = parser.parse(content_type: "application/zip", raw_content: zipped("#{mark}descrição,cidade\nPeça,São Paulo\n"))

      expect(result.valid_records.first[:payload]).to eq("descrição" => "Peça", "cidade" => "São Paulo")
    end
  end

  it "fails for good when the csv is not UTF-8" do
    content = zipped("descrição\nPeça\n".encode(Encoding::ISO_8859_1))

    expect { parser.parse(content_type: "application/zip", raw_content: content) }
      .to raise_error(SgWorker::TerminalProcessingError, "invalid_csv: utf-8 required")
  end

  it "accepts semicolon-separated csv" do
    csv = "name;cpf\nAlice;123\nBob;456\n"

    result = parser.parse(content_type: "text/csv", raw_content: csv)

    expect(result.input_rows).to eq(2)
    expect(result.valid_rows).to eq(2)
    expect(result.invalid_rows).to eq(0)
  end

  it "fails when zip has more than one csv entry" do
    io = StringIO.new
    Zip::OutputStream.write_buffer(io) do |zip|
      zip.put_next_entry("first.csv")
      zip.write("name,cpf\nAlice,123\n")
      zip.put_next_entry("second.csv")
      zip.write("name,cpf\nBob,456\n")
    end
    io.rewind

    expect do
      parser.parse(content_type: "application/zip", raw_content: io.read)
    end.to raise_error(SgWorker::TerminalProcessingError, /zip_with_multiple_csv_entries/)
  end

  it "fails with csv_header_required on an empty csv" do
    expect { parser.parse(content_type: "text/csv", raw_content: "") }
      .to raise_error(SgWorker::TerminalProcessingError, "csv_header_required")
  end

  describe "reading limits" do
    it "defines row, cell and column limits" do
      expect(described_class::MAX_ROWS).to eq(500_000)
      expect(described_class::MAX_CELLS).to eq(4_000_000)
      expect(described_class::MAX_COLUMNS).to eq(16_384)
      expect(described_class::MAX_JSON_VALUES).to eq(4_500_000)
    end

    it "keeps the first value of a repeated csv column and fills a short row with blanks" do
      result = parser.parse(content_type: "text/csv", raw_content: "a,a,b\n1,2\n")

      expect(result.valid_records.map { |record| record[:payload] }).to eq([{ "a" => "1", "b" => "" }])
    end

    it "stops reading csv as soon as the row limit is exceeded" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_ROWS", 2)
      csv = "name\nAlice\nBob\nCarol\n\"unclosed\n"

      expect { parser.parse(content_type: "text/csv", raw_content: csv) }
        .to raise_error(SgWorker::ProcessingLimitError, "row_limit_exceeded")
    end

    it "rejects csv exceeding the cell limit" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_CELLS", 3)
      csv = "name,cpf\nAlice,1\nBob,2\n"

      expect { parser.parse(content_type: "text/csv", raw_content: csv) }
        .to raise_error(SgWorker::ProcessingLimitError, "cell_limit_exceeded")
    end

    it "rejects csv exceeding the column limit before parsing with CSV" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_COLUMNS", 2)
      allow(CSV).to receive(:new).and_call_original
      csv = "a,b,c\n1,2,3\n"

      expect { parser.parse(content_type: "text/csv", raw_content: csv) }
        .to raise_error(SgWorker::ProcessingLimitError, "column_limit_exceeded")
      expect(CSV).not_to have_received(:new)
    end

    it "rejects csv whose header line exceeds the byte limit before parsing with CSV" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_CSV_HEADER_BYTES", 32)
      allow(CSV).to receive(:new).and_call_original
      csv = "#{"a" * 40}\n1\n"

      expect { parser.parse(content_type: "text/csv", raw_content: csv) }
        .to raise_error(SgWorker::ProcessingLimitError, "csv_header_limit_exceeded")
      expect(CSV).not_to have_received(:new)
    end

    it "stops reading ndjson as soon as the row limit is exceeded" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_ROWS", 2)
      ndjson = "{\"a\":\"1\"}\n{\"a\":\"2\"}\n{\"a\":\"3\"}\n{invalid-json\n"

      expect { parser.parse(content_type: "application/x-ndjson", raw_content: ndjson) }
        .to raise_error(SgWorker::ProcessingLimitError, "row_limit_exceeded")
    end

    it "rejects an ndjson line exceeding the byte limit before JSON parsing" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_NDJSON_LINE_BYTES", 32)
      allow(JSON).to receive(:parse).and_call_original
      ndjson = "{\"a\":\"#{"x" * 40}\"}\n"

      expect { parser.parse(content_type: "application/x-ndjson", raw_content: ndjson) }
        .to raise_error(SgWorker::ProcessingLimitError, "ndjson_line_limit_exceeded")
      expect(JSON).not_to have_received(:parse)
    end

    it "rejects json exceeding the byte limit before JSON parsing" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_JSON_BYTES", 64)
      allow(JSON).to receive(:parse).and_call_original
      payload = [{ a: "x" * 80 }].to_json

      expect { parser.parse(content_type: "application/json", raw_content: payload) }
        .to raise_error(SgWorker::ProcessingLimitError, "json_size_limit_exceeded")
      expect(JSON).not_to have_received(:parse)
    end

    it "rejects json exceeding row, cell or column limits" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_ROWS", 2)
      expect { parser.parse(content_type: "application/json", raw_content: [{ a: 1 }, { a: 2 }, { a: 3 }].to_json) }
        .to raise_error(SgWorker::ProcessingLimitError, "row_limit_exceeded")

      stub_const("SgWorker::Processing::CsvZipParser::MAX_CELLS", 3)
      expect { parser.parse(content_type: "application/json", raw_content: [{ a: 1, b: 2 }, { a: 3, b: 4 }].to_json) }
        .to raise_error(SgWorker::ProcessingLimitError, "cell_limit_exceeded")

      stub_const("SgWorker::Processing::CsvZipParser::MAX_COLUMNS", 2)
      expect { parser.parse(content_type: "application/json", raw_content: [{ a: 1, b: 2, c: 3 }].to_json) }
        .to raise_error(SgWorker::ProcessingLimitError, "column_limit_exceeded")
    end

    it "rejects xlsx exceeding row, cell or column limits while streaming xml" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_ROWS", 2)
      row_sheet = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="A1"><v>h</v></c></row>
            <row r="2"><c r="A2"><v>1</v></c></row>
            <row r="3"><c r="A3"><v>2</v></c></row>
            <row r="4"><c r="A4"><v>3</v></c></row>
          </sheetData>
        </worksheet>
      XML
      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(row_sheet)) }
        .to raise_error(SgWorker::ProcessingLimitError, "row_limit_exceeded")

      stub_const("SgWorker::Processing::CsvZipParser::MAX_ROWS", 10)
      stub_const("SgWorker::Processing::CsvZipParser::MAX_CELLS", 2)
      cell_sheet = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="A1"><v>1</v></c><c r="B1"><v>2</v></c></row>
            <row r="2"><c r="A2"><v>3</v></c></row>
          </sheetData>
        </worksheet>
      XML
      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(cell_sheet)) }
        .to raise_error(SgWorker::ProcessingLimitError, "cell_limit_exceeded")

      stub_const("SgWorker::Processing::CsvZipParser::MAX_CELLS", 10)
      stub_const("SgWorker::Processing::CsvZipParser::MAX_COLUMNS", 2)
      col_sheet = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="A1"><v>1</v></c><c r="B1"><v>2</v></c><c r="C1"><v>3</v></c></row>
          </sheetData>
        </worksheet>
      XML
      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(col_sheet)) }
        .to raise_error(SgWorker::ProcessingLimitError, "column_limit_exceeded")
    end

    it "rejects an xlsx with a far column reference before expanding it" do
      sheet_xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="XFE1"><v>1</v></c></row>
          </sheetData>
        </worksheet>
      XML
      allow(parser).to receive(:parse_xlsx_with_roo)
      allow(parser).to receive(:parse_xlsx_minimal)

      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(sheet_xml)) }
        .to raise_error(SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds")

      expect(parser).not_to have_received(:parse_xlsx_with_roo)
      expect(parser).not_to have_received(:parse_xlsx_minimal)
    end

    it "rejects an xlsx with a far row reference before expanding it" do
      sheet_xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="#{described_class::MAX_ROWS + 2}"><c r="A#{described_class::MAX_ROWS + 2}"><v>1</v></c></row>
          </sheetData>
        </worksheet>
      XML
      allow(parser).to receive(:parse_xlsx_with_roo)
      allow(parser).to receive(:parse_xlsx_minimal)

      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(sheet_xml)) }
        .to raise_error(SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds")

      expect(parser).not_to have_received(:parse_xlsx_with_roo)
      expect(parser).not_to have_received(:parse_xlsx_minimal)
    end

    it "allows a header row plus MAX_ROWS data rows in xlsx" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_ROWS", 2)
      sheet_xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="A1"><v>1</v></c></row>
            <row r="2"><c r="A2"><v>10</v></c></row>
            <row r="3"><c r="A3"><v>20</v></c></row>
          </sheetData>
        </worksheet>
      XML

      result = parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: full_xlsx(sheet_xml: sheet_xml))

      expect(result.input_rows).to eq(2)
      expect(result.valid_rows).to eq(2)
    end

    it "allows the last row of the default limit in the xlsx listener" do
      sheet_xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="#{described_class::MAX_ROWS + 1}"><c r="A#{described_class::MAX_ROWS + 1}"><v>1</v></c></row>
          </sheetData>
        </worksheet>
      XML
      listener = SgWorker::Processing::XlsxLimitListener.new(
        max_rows: described_class::MAX_ROWS,
        max_cells: described_class::MAX_CELLS,
        max_columns: described_class::MAX_COLUMNS,
        max_nodes: Float::INFINITY
      )

      expect { Nokogiri::XML::SAX::Parser.new(listener).parse_memory(sheet_xml) }.not_to raise_error
      expect(listener.node_count).to eq(8)
    end

    it "validates worksheet targets resolved from workbook relationships outside xl/worksheets" do
      sheet_xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="XFE1"><v>1</v></c></row>
          </sheetData>
        </worksheet>
      XML
      content = full_xlsx(sheet_xml: sheet_xml, sheet_path: "xl/custom/sheet1.xml", rel_target: "custom/sheet1.xml")
      allow(parser).to receive(:parse_xlsx_with_roo)
      allow(parser).to receive(:parse_xlsx_minimal)

      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: content) }
        .to raise_error(SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds")

      expect(parser).not_to have_received(:parse_xlsx_with_roo)
      expect(parser).not_to have_received(:parse_xlsx_minimal)
    end

    it "rejects a sparse xlsx whose last_row times header count exceeds MAX_CELLS before mapping rows" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_CELLS", 500)
      header_cells = (0...10).map { |i| "<c r=\"#{("A".ord + i).chr}1\"><v>#{i + 1}</v></c>" }.join
      sheet_xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">#{header_cells}</row>
            <row r="100"><c r="A100"><v>1</v></c></row>
          </sheetData>
        </worksheet>
      XML
      allow(parser).to receive(:parse_records).and_call_original
      allow(parser).to receive(:parse_xlsx_minimal).and_call_original

      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: full_xlsx(sheet_xml: sheet_xml)) }
        .to raise_error(SgWorker::ProcessingLimitError, "cell_limit_exceeded")

      expect(parser).not_to have_received(:parse_records)
      expect(parser).not_to have_received(:parse_xlsx_minimal)
    end

    it "rejects an xlsx with oversized hyperlink or mergeCell ranges before expanding it" do
      hyperlink_oob = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
                   xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData>
          <hyperlinks><hyperlink ref="A1:XFD1048576" r:id="rId1"/></hyperlinks>
        </worksheet>
      XML
      hyperlink_area = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
                   xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData>
          <hyperlinks><hyperlink ref="A1:Z200000" r:id="rId1"/></hyperlinks>
        </worksheet>
      XML
      merge_area = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData>
          <mergeCells count="1"><mergeCell ref="A1:Z200000"/></mergeCells>
        </worksheet>
      XML
      allow(parser).to receive(:parse_xlsx_with_roo)
      allow(parser).to receive(:parse_xlsx_minimal)

      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(hyperlink_oob)) }
        .to raise_error(SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds")
      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(hyperlink_area)) }
        .to raise_error(SgWorker::ProcessingLimitError, "cell_limit_exceeded")
      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(merge_area)) }
        .to raise_error(SgWorker::ProcessingLimitError, "cell_limit_exceeded")

      expect(parser).not_to have_received(:parse_xlsx_with_roo)
      expect(parser).not_to have_received(:parse_xlsx_minimal)
    end

    it "rejects an xlsx when non-sheet parts exceed the expanded size limit" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_XLSX_NON_SHEET_BYTES", 2_048)
      sheet_xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData>
        </worksheet>
      XML
      items = (0...150).map { |i| "<si><t>str_#{i}_#{i * 17}</t></si>" }.join
      shared_strings = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">#{items}</sst>"
      content = full_xlsx(sheet_xml: sheet_xml, extra_entries: { "xl/sharedStrings.xml" => shared_strings })
      allow(parser).to receive(:parse_xlsx_with_roo)
      allow(parser).to receive(:parse_xlsx_minimal)

      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: content) }
        .to raise_error(SgWorker::ProcessingLimitError, "xlsx_part_size_limit_exceeded")

      expect(parser).not_to have_received(:parse_xlsx_with_roo)
      expect(parser).not_to have_received(:parse_xlsx_minimal)
    end

    it "accepts an xlsx whose declared dimension covers whole columns that hold no cell" do
      sheet_xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <dimension ref="A1:A1048576"/>
          <sheetData>
            <row r="1"><c r="A1" t="str"><v>name</v></c></row>
            <row r="2"><c r="A2" t="str"><v>Alice</v></c></row>
          </sheetData>
        </worksheet>
      XML

      result = parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(sheet_xml))

      expect(result.valid_records.map { |record| record[:payload] }).to eq([{ "name" => "Alice" }])
    end

    it "rejects an xlsx with a far cell reference before expanding it" do
      sheet_xml = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="XFE1"><v>1</v></c></row>
          </sheetData>
        </worksheet>
      XML
      allow(parser).to receive(:parse_xlsx_with_roo)
      allow(parser).to receive(:parse_xlsx_minimal)

      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(sheet_xml)) }
        .to raise_error(SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds")

      expect(parser).not_to have_received(:parse_xlsx_with_roo)
      expect(parser).not_to have_received(:parse_xlsx_minimal)
    end

    it "bounds the first csv record up to the first line break outside quotes" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_COLUMNS", 3)
      allow(CSV).to receive(:new).and_call_original

      expect { parser.parse(content_type: "text/csv", raw_content: "\"a\nb\",a,a,a\n1,2,3,4\n") }
        .to raise_error(SgWorker::ProcessingLimitError, "column_limit_exceeded")

      stub_const("SgWorker::Processing::CsvZipParser::MAX_CSV_HEADER_BYTES", 32)
      expect { parser.parse(content_type: "text/csv", raw_content: "\"a\n#{"b" * 40}\",c\n1,2\n") }
        .to raise_error(SgWorker::ProcessingLimitError, "csv_header_limit_exceeded")
      expect(CSV).not_to have_received(:new)
    end

    it "bounds every other csv record before parsing with CSV" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_COLUMNS", 3)
      stub_const("SgWorker::Processing::CsvZipParser::MAX_CSV_LINE_SEPARATORS", 5)
      allow(CSV).to receive(:new).and_call_original

      ["a,b\n1,2,3,4\n", "a,b\r\n\"x\r\ny\",2,3,4\r\n", "a,b\n\",,,,,,\",1\n"].each do |csv|
        expect { parser.parse(content_type: "text/csv", raw_content: csv) }
          .to raise_error(SgWorker::ProcessingLimitError, "column_limit_exceeded")
      end
      expect(CSV).not_to have_received(:new)
    end

    it "rejects a csv record exceeding the byte limit before parsing with CSV" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_CSV_RECORD_BYTES", 32)
      allow(CSV).to receive(:new).and_call_original

      expect { parser.parse(content_type: "text/csv", raw_content: "a\n1\n\"#{"x\n" * 20}\"\n") }
        .to raise_error(SgWorker::ProcessingLimitError, "csv_record_limit_exceeded")
      expect(CSV).not_to have_received(:new)
    end

    it "accepts quoted separators, quotes and line breaks within the csv limits" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_COLUMNS", 3)

      ["\n", "\r\n", "\r"].each do |line_break|
        csv = ["\"a\nb\",c", "\"1,2,3,4\",\"say \"\"hi\"\", ok\"", "x,\"y#{line_break}z\""].join(line_break)
        csv = csv.sub("\n", " ") unless line_break == "\n"
        header = line_break == "\n" ? "a\nb" : "a b"

        result = parser.parse(content_type: "text/csv", raw_content: csv)

        expect(result.valid_records.map { |record| record[:payload] })
          .to eq([{ header => "1,2,3,4", "c" => "say \"hi\", ok" }, { header => "x", "c" => "y#{line_break}z" }])
      end
    end

    it "rejects long column names repeated in too many records" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_KEY_BYTES", 100)
      name = "k" * 40

      expect { parser.parse(content_type: "text/csv", raw_content: "#{name}\n1\n2\n3\n") }
        .to raise_error(SgWorker::ProcessingLimitError, "value_size_limit_exceeded")
      expect { parser.parse(content_type: "application/json", raw_content: Array.new(3) { { name => 1 } }.to_json) }
        .to raise_error(SgWorker::ProcessingLimitError, "value_size_limit_exceeded")
    end

    it "bounds the column names of the quarantined records apart from the others" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_QUARANTINED_KEY_BYTES", 100)
      name = "k" * 40
      valid = Array.new(5) { { name => "1" } }
      empty = Array.new(3) { { name => "" } }

      expect(parser.parse(content_type: "text/csv", raw_content: "#{name},b\n#{"1,2\n" * 5}").valid_rows).to eq(5)
      expect(parser.parse(content_type: "application/json", raw_content: valid.to_json).valid_rows).to eq(5)
      expect { parser.parse(content_type: "text/csv", raw_content: "#{name},b\n#{",\n" * 3}") }
        .to raise_error(SgWorker::ProcessingLimitError, "value_size_limit_exceeded")
      expect { parser.parse(content_type: "application/json", raw_content: empty.to_json) }
        .to raise_error(SgWorker::ProcessingLimitError, "value_size_limit_exceeded")
    end

    it "accepts a file at the floor of the product whose column names are long" do
      names = ("a".."j").map { |letter| letter * 28 }
      csv = "#{names.join(",")}\n#{"#{Array.new(10, "1").join(",")}\n" * 250_000}"

      expect(parser.parse(content_type: "text/csv", raw_content: csv).valid_rows).to eq(250_000)
    end

    it "counts the values of a json file, nested ones included, before JSON parsing" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_JSON_VALUES", 10)
      allow(JSON).to receive(:parse).and_call_original

      ["[#{(["{}"] * 11).join(",")}]", "[[#{(["[]"] * 11).join(",")}]]"].each do |json|
        expect { parser.parse(content_type: "application/json", raw_content: json) }
          .to raise_error(SgWorker::ProcessingLimitError, "cell_limit_exceeded")
      end
      expect(JSON).not_to have_received(:parse)

      text = "\\\"[{,,,,,,,,,,,,\\"
      result = parser.parse(content_type: "application/json", raw_content: [{ a: text, b: "x" }].to_json)
      expect(result.valid_records.first[:payload]).to eq("a" => text, "b" => "x")
    end

    it "rejects comments in json, which could hide values from the count" do
      allow(JSON).to receive(:parse).and_call_original

      [%([/*"*/{},{}]), %([{}] // "\n), "/**/[]"].each do |json|
        expect { parser.parse(content_type: "application/json", raw_content: json) }
          .to raise_error(SgWorker::TerminalProcessingError, /invalid_json/)
      end
      expect(JSON).not_to have_received(:parse)

      result = parser.parse(content_type: "application/json", raw_content: %([{"url":"https://a.test/*b*/"}]))
      expect(result.valid_records.first[:payload]).to eq("url" => "https://a.test/*b*/")
    end

    it "reads rich text as plain text and keeps a repeated text once" do
      rows = (2..3).map { |row| %(<row r="#{row}"><c r="A#{row}" t="s"><v>1</v></c></row>) }.join
      header = %(<row r="1"><c r="A1" t="s"><v>0</v></c></row>)
      sheet_xml = %(<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>#{header}#{rows}</sheetData></worksheet>)
      shared = <<~XML
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <si><t>name</t></si><si><r><rPr><b/></rPr><t>bold </t></r><r><t>and plain</t></r></si>
        </sst>
      XML

      result = parser.parse(
        content_type: described_class::XLSX_CONTENT_TYPE,
        raw_content: full_xlsx(sheet_xml: sheet_xml, extra_entries: { "xl/sharedStrings.xml" => shared })
      )

      values = result.valid_records.map { |record| record[:payload]["name"] }
      expect(values).to eq(["bold and plain"] * 2)
      expect(values.first).to equal(values.last)
    end

    it "counts nested values of an ndjson record that is not an object" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_CELLS", 5)

      expect { parser.parse(content_type: "application/x-ndjson", raw_content: "[[],[],[]]\n[[],[],{}]\n") }
        .to raise_error(SgWorker::ProcessingLimitError, "cell_limit_exceeded")
    end

    it "checks every xlsx part, whatever name leads the reader to it" do
      far = sheet_with_hyperlink(%(ref="A1:XFD1048576"))
      near = sheet_with_hyperlink(%(ref="A1"))
      decoy = <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="hidden.bin"/>
        </Relationships>
      XML
      contents = [
        full_xlsx(sheet_xml: far, sheet_path: "xl/data/sheet1.xml", rel_target: "sheet1.xml"),
        full_xlsx(sheet_xml: near, extra_entries: { "a/workbook.xml.rels" => decoy, "xl/hidden.bin" => far }),
        full_xlsx(sheet_xml: far, extra_entries: { "xl/worksheets/SHEET1.xml" => near }),
        full_xlsx(sheet_xml: sheet_with_hyperlink(%(r:ref="A1:XFD1048576"))),
        full_xlsx(sheet_xml: far.encode(Encoding::UTF_16).b),
        full_xlsx(sheet_xml: sheet_with_hyperlink(%(ref="#{"A" * 40}1")))
      ]
      allow(parser).to receive(:parse_xlsx_with_roo)
      allow(parser).to receive(:parse_xlsx_minimal)

      contents.each do |content|
        expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: content) }
          .to raise_error(SgWorker::ProcessingLimitError, "xlsx_cell_reference_out_of_bounds")
      end
      expect(parser).not_to have_received(:parse_xlsx_with_roo)
      expect(parser).not_to have_received(:parse_xlsx_minimal)
    end

    it "accepts an xlsx with images and other parts that are not xml" do
      extra = { "xl/media/image1.png" => "\x89PNG\r\n<<\x00".b, "xl/printerSettings/printerSettings1.bin" => "\x00<a".b, "docProps/empty.xml" => "" }

      result = parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: full_xlsx(sheet_xml: text_sheet, extra_entries: extra))

      expect(result.valid_rows).to eq(1)
    end

    it "rejects an xlsx part with too many nodes, an oversized tag or a document type" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_XLSX_TREE_NODES", 50)
      styles = "<styleSheet>#{"<a/>" * 60}</styleSheet>"
      disguised = "<worksheet>#{"<a/>" * 30}</worksheet>"
      attributes = "<styleSheet>#{"<a b=\"1\" c=\"2\"/>" * 20}</styleSheet>"
      twice = { "xl/workbook2/workbook.xml" => disguised, "xl/comments1.xml" => disguised }
      [{ "xl/styles.xml" => styles }, { "xl/styles.xml" => attributes }, twice].each do |extra|
        expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: full_xlsx(sheet_xml: text_sheet, extra_entries: extra)) }
          .to raise_error(SgWorker::ProcessingLimitError, "xlsx_part_size_limit_exceeded")
      end

      stub_const("SgWorker::Processing::XlsxArchiveValidator::MAX_BYTES_BETWEEN_TAGS", 1_024)
      wide_tag = "<styleSheet #{(1..200).map { |i| "a#{i}=\"#{i * 7919}\"" }.join(" ")}/>"
      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_styles(wide_tag)) }
        .to raise_error(SgWorker::ProcessingLimitError, "xlsx_part_size_limit_exceeded")

      with_type = "<!DOCTYPE styleSheet [<!ENTITY a \"b\">]><styleSheet>&a;</styleSheet>"
      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_styles(with_type)) }
        .to raise_error(SgWorker::TerminalProcessingError, /invalid_xlsx/)
    end

    it "rejects an xlsx whose sheet is not well-formed" do
      broken = text_sheet.sub("</sheetData>", "")

      expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: full_xlsx(sheet_xml: broken)) }
        .to raise_error(SgWorker::TerminalProcessingError, /invalid_xlsx/)
    end

    it "rejects an xlsx that repeats one long shared text in many cells" do
      stub_const("SgWorker::Processing::CsvZipParser::MAX_VALUE_BYTES", 1_000)
      rows = (2..6).map { |row| %(<row r="#{row}"><c r="A#{row}" t="s"><v>1</v></c></row>) }.join
      header = %(<row r="1"><c r="A1" t="s"><v>0</v></c></row>)
      sheet_xml = %(<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>#{header}#{rows}</sheetData></worksheet>)
      shared = %(<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><si><t>name</t></si><si><t>#{"x" * 300} </t></si></sst>)

      [full_xlsx(sheet_xml: sheet_xml, extra_entries: { "xl/sharedStrings.xml" => shared }), xlsx_with_sheet(sheet_xml, shared)].each do |content|
        expect { parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: content) }
          .to raise_error(SgWorker::ProcessingLimitError, "value_size_limit_exceeded")
      end
    end

    it "reads a minimal xlsx keeping only the cells under a header" do
      sheet_xml = <<~XML
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
          <row r="1"><c r="A1"><v>id</v></c><c r="B1" t="s"><v>0</v></c></row>
          <row r="2"><c r="B2"><v>x</v></c><c r="XFD2"><v>9</v></c></row>
          <row r="3"/>
        </sheetData></worksheet>
      XML
      shared = "<sst><si><r><t>na</t></r><r><t>me</t></r><rPh><t>x</t></rPh></si></sst>"

      result = parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: xlsx_with_sheet(sheet_xml, shared))

      expect(result.valid_records).to eq([{ row_number: 2, payload: { "id" => "", "name" => "x" } }])
      expect(result.invalid_records.first).to include(row_number: 3, code: "empty_record")
    end
  end

  def xlsx_with_styles(styles)
    full_xlsx(sheet_xml: text_sheet, extra_entries: { "xl/styles.xml" => styles })
  end

  def text_sheet
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetData><row r="1"><c r="A1"><v>1</v></c></row><row r="2"><c r="A2"><v>2</v></c></row></sheetData>
      </worksheet>
    XML
  end

  def sheet_with_hyperlink(ref)
    <<~XML
      <?xml version="1.0"?>
      <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
                 xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheetData><row r="1"><c r="A1"><v>1</v></c></row></sheetData>
        <hyperlinks><hyperlink #{ref} r:id="rId1"/></hyperlinks>
      </worksheet>
    XML
  end

  def zipped(csv)
    Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry("batch.csv")
      zip.write(csv)
    end.string
  end

  describe "workbook structure" do
    let(:sheet_xml) do
      <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1"><c r="A1" t="str"><v>name</v></c></row>
            <row r="2"><c r="A2" t="str"><v>Alice</v></c></row>
          </sheetData>
        </worksheet>
      XML
    end

    def parse_workbook(content)
      parser.parse(content_type: described_class::XLSX_CONTENT_TYPE, raw_content: content)
    end

    def workbook_with(targets:, sheets: targets.size)
      type = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet"
      relationships = targets.each_with_index.map do |target, index|
        %(<Relationship Id="rId#{index + 1}" Type="#{type}" #{%(Target="#{target}") if target}/>)
      end
      declared = (1..sheets).map { |number| %(<sheet name="S#{number}" sheetId="#{number}" r:id="rId#{number}"/>) }
      namespaces = {
        main: "http://schemas.openxmlformats.org/spreadsheetml/2006/main",
        r: "http://schemas.openxmlformats.org/officeDocument/2006/relationships",
        package: "http://schemas.openxmlformats.org/package/2006/relationships"
      }
      full_xlsx(
        sheet_xml: sheet_xml,
        extra_entries: {
          "xl/workbook.xml" => %(<workbook xmlns="#{namespaces[:main]}" xmlns:r="#{namespaces[:r]}"><sheets>#{declared.join}</sheets></workbook>),
          "xl/_rels/workbook.xml.rels" => %(<Relationships xmlns="#{namespaces[:package]}">#{relationships.join}</Relationships>)
        }
      )
    end

    def expect_refused_before_opening(content)
      allow(parser).to receive(:parse_xlsx_with_roo)
      allow(parser).to receive(:parse_xlsx_minimal)

      expect { parse_workbook(content) }.to raise_error(SgWorker::FileNotClearedError, "zip_entry_unsafe")
      expect(parser).not_to have_received(:parse_xlsx_with_roo)
      expect(parser).not_to have_received(:parse_xlsx_minimal)
    end

    it "reads a worksheet referred to by a relative or an absolute path" do
      ["worksheets/sheet1.xml", "/xl/worksheets/sheet1.xml"].each do |target|
        expect(parse_workbook(workbook_with(targets: [target])).valid_rows).to eq(1)
      end
    end

    it "accepts a worksheet reference only in the expected form" do
      ["worksheets/(sheet1).xml", "worksheets/sheet+.xml", "sheet1.xml", "worksheets/sheet1", "worksheets/a b.xml", nil].each do |target|
        expect_refused_before_opening(workbook_with(targets: [target], sheets: 1))
      end
    end

    it "accepts each worksheet part once" do
      expect_refused_before_opening(workbook_with(targets: ["worksheets/sheet1.xml", "/xl/worksheets/sheet1.xml"]))
      expect_refused_before_opening(workbook_with(targets: ["worksheets/sheet1.xml", "worksheets/sheet1.xml"]))
    end

    it "accepts no more sheets than the archive has parts" do
      expect_refused_before_opening(workbook_with(targets: ["worksheets/sheet1.xml"], sheets: 20))
    end

    def relationships_declaring(encoding)
      type = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet"
      <<~XML
        <?xml version="1.0" encoding="#{encoding}"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="#{type}" Target="worksheets/sheet1.xml"/>
        </Relationships>
      XML
    end

    it "accepts xml parts declared as utf-8 or utf-16" do
      utf16 = "\uFEFF#{relationships_declaring("UTF-16")}".encode("UTF-16LE").b
      [relationships_declaring("utf-8"), utf16].each do |relationships|
        content = full_xlsx(sheet_xml: sheet_xml, extra_entries: { "xl/_rels/workbook.xml.rels" => relationships })

        expect(parse_workbook(content).valid_rows).to eq(1)
      end
    end

    it "refuses an xml part declared in another encoding" do
      allow(parser).to receive(:parse_xlsx_with_roo)

      %w[UTF-7 ISO-8859-1 windows-1252].each do |encoding|
        content = full_xlsx(sheet_xml: sheet_xml, extra_entries: { "xl/_rels/workbook.xml.rels" => relationships_declaring(encoding) })

        expect { parse_workbook(content) }.to raise_error(SgWorker::TerminalProcessingError, "invalid_xlsx: unsupported encoding")
      end
      expect(parser).not_to have_received(:parse_xlsx_with_roo)
    end

    it "refuses a relationship whose type is not a plain address" do
      relationships = relationships_declaring("UTF-8").sub("relationships/worksheet", "relationships/worksheet&amp;x")

      expect_refused_before_opening(full_xlsx(sheet_xml: sheet_xml, extra_entries: { "xl/_rels/workbook.xml.rels" => relationships }))
    end

    it "checks the names and the count of folder entries too" do
      expect_refused_before_opening(full_xlsx(sheet_xml: sheet_xml, extra_entries: { "xl/comments1001.xml\n/" => "" }))

      folders = (1..described_class::MAX_XLSX_ENTRIES).to_h { |number| ["folder#{number}/", ""] }
      expect { parse_workbook(full_xlsx(sheet_xml: sheet_xml, extra_entries: folders)) }
        .to raise_error(SgWorker::FileNotClearedError, "zip_too_many_entries")
    end

    it "accepts a numbered part only within the entry limit" do
      ["xl/comments1001.xml", "xl/worksheets/_rels/sheet1001.xml.rels", "xl/drawings/_rels/drawing1001.xml.rels"].each do |name|
        expect_refused_before_opening(full_xlsx(sheet_xml: sheet_xml, extra_entries: { name => "<a/>" }))
      end
    end
  end

  describe "content that cannot be kept as it is" do
    it "counts the bytes of a record that is not an object and keeps only the start of a long one" do
      records = [["x" * 10_000], 7]

      result = parser.parse(content_type: "application/json", raw_content: records.to_json)

      payloads = result.invalid_records.map { |record| record[:payload] }
      expect(payloads.first.bytesize).to eq(described_class::MAX_INVALID_RECORD_BYTES)
      expect(payloads.last).to eq(7)

      stub_const("SgWorker::Processing::CsvZipParser::MAX_VALUE_BYTES", 1_000)
      expect { parser.parse(content_type: "application/json", raw_content: records.to_json) }
        .to raise_error(SgWorker::ProcessingLimitError, "value_size_limit_exceeded")
    end

    it "reports where a json or ndjson file is invalid without quoting it" do
      { "application/json" => %([{"a": 12345678900x}]), "application/x-ndjson" => %({"a":1}\n12345678900 x\n) }.each do |content_type, content|
        expect { parser.parse(content_type: content_type, raw_content: content) }.to raise_error(SgWorker::TerminalProcessingError) do |error|
          expect(error.message).to match(/\Ainvalid_(json|ndjson): line \d+/)
          expect(error.message).not_to include("123456")
        end
      end
    end

    it "refuses json and ndjson that are not utf-8" do
      { "application/json" => "[{\"a\":\"\xFF\"}]".b, "application/x-ndjson" => "{\"a\":\"\xFF\"}\n".b }.each do |content_type, content|
        expect { parser.parse(content_type: content_type, raw_content: content) }
          .to raise_error(SgWorker::TerminalProcessingError, /utf-8 required/)
      end
    end

    it "refuses for good a record with a number out of range" do
      { "application/json" => "[[1e999]]", "application/x-ndjson" => "[1e999]\n" }.each do |content_type, content|
        expect { parser.parse(content_type: content_type, raw_content: content) }
          .to raise_error(SgWorker::TerminalProcessingError, "invalid_json: number out of range")
      end
    end

    it "accepts a number with as many digits as the limit" do
      number = "1" * described_class::MAX_JSON_NUMBER_DIGITS

      expect(parser.parse(content_type: "application/json", raw_content: %([{"a": #{number}}])).valid_rows).to eq(1)
    end

    it "bounds the digits of one number in json and ndjson" do
      number = "1" * (described_class::MAX_JSON_NUMBER_DIGITS + 1)
      { "application/json" => %([{"a": #{number}}]), "application/x-ndjson" => %({"a": #{number}}\n) }.each do |content_type, content|
        expect { parser.parse(content_type: content_type, raw_content: content) }
          .to raise_error(SgWorker::ProcessingLimitError, "value_size_limit_exceeded")
      end

      expect(parser.parse(content_type: "application/json", raw_content: %([{"a": "#{number}"}])).valid_rows).to eq(1)
    end
  end

  def xlsx_with_sheet(sheet_xml, shared_strings = nil)
    Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry("xl/worksheets/sheet1.xml")
      zip.write(sheet_xml)
      next unless shared_strings

      zip.put_next_entry("xl/sharedStrings.xml")
      zip.write(shared_strings)
    end.string
  end

  def full_xlsx(sheet_xml:, sheet_path: "xl/worksheets/sheet1.xml", rel_target: "worksheets/sheet1.xml", extra_entries: {})
    content_types = <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/#{sheet_path}" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
      </Types>
    XML
    root_rels = <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
      </Relationships>
    XML
    workbook = <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets>
      </workbook>
    XML
    workbook_rels = <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="#{rel_target}"/>
        <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
      </Relationships>
    XML
    styles = <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellXfs>
      </styleSheet>
    XML

    entries = {
      "[Content_Types].xml" => content_types,
      "_rels/.rels" => root_rels,
      "xl/workbook.xml" => workbook,
      "xl/_rels/workbook.xml.rels" => workbook_rels,
      "xl/styles.xml" => styles,
      sheet_path => sheet_xml
    }.merge(extra_entries)

    Zip::OutputStream.write_buffer do |zip|
      entries.each do |name, body|
        zip.put_next_entry(name)
        zip.write(body)
      end
    end.string
  end
end
