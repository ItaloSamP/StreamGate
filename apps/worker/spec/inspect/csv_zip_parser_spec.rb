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

  def zipped(csv)
    Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry("batch.csv")
      zip.write(csv)
    end.string
  end
end
