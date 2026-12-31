# frozen_string_literal: true

require "spec_helper"
require "roo"
require "tempfile"
require "zip"

# Roo's own reading of the same file is the reference.
RSpec.describe SgWorker::Processing::XlsxSheetReader do
  let(:namespace) { %(xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main") }
  let(:relationships) { "http://schemas.openxmlformats.org/officeDocument/2006/relationships" }
  let(:styles) do
    ids = [0, 1, 2, 9, 10, 14, 18, 20, 21, 22, 46, 49, 164]
    formats = ids.map { |id| %(<xf numFmtId="#{id}"/>) }.join
    %(<styleSheet #{namespace}><numFmts><numFmt numFmtId="164" formatCode="yyyy-mm-dd hh:mm"/></numFmts><cellXfs>#{formats}</cellXfs></styleSheet>)
  end
  let(:shared) do
    <<~XML
      <sst #{namespace}><si><t>plain</t></si><si><r><rPr><sz val="1"/></rPr><t>two </t></r><r><t>runs</t></r><rPh><t>no</t></rPh></si>
      <si><t>a_x000D_b &amp; c</t></si><si/><si><t><![CDATA[raw <text>]]></t></si></sst>
    XML
  end

  it "returns the same values as Roo for every type and format" do
    numbers = %w[0 1 42 -7 0.25 1.5 44561 44561.75 1E3 1.5E-2 #N/A]
    typed = (0..12).map do |style|
      cells = numbers.each_index.map { |index| %(<c r="#{(66 + index).chr}#{style + 1}" s="#{style}"><v>#{numbers[index]}</v></c>) }
      %(<row r="#{style + 1}">#{cells.join}</row>)
    end

    expect_same_as_roo(typed.join)
    expect_same_as_roo(typed.join, workbook_properties: %(<workbookPr date1904="1"/>))
  end

  it "returns the same values as Roo for texts, booleans, formulas and unusual positions" do
    expect_same_as_roo(<<~XML)
      <row r="2"><c r="C2" t="s"><v>0</v></c><c r="D2" t="s"><v>1</v></c><c r="E2" t="s"><v>2</v></c><c r="F2" t="s"><v>3</v></c><c r="G2" t="s"><v>4</v></c></row>
      <row r="3"><c r="C3" t="b"><v>1</v></c><c r="D3" t="b"><v>0</v></c><c r="E3" t="str"><f>A1&amp;"x"</f><v>text &lt;v&gt;</v></c><c r="F3" s="5"/></row>
      <row r="4"><c r="D9" t="inlineStr"><is><r><t>in</t></r><r><t>line</t></r></is></c><c r="C4" t="inlineStr"><is><t></t></is></c></row>
      <row><c><v>5</v></c><c t="str"><v>by position</v></c><c r="C4"><f>1+1</f><v>2</v></c><c r="C4"><v>3</v></c></row>
      <row r="12"><c r="Z12" t="str"><v></v></c><extLst><c r="AA12"><v>9</v></c></extLst></row>
    XML
  end

  def expect_same_as_roo(rows, workbook_properties: "")
    parts = {
      "xl/workbook.xml" => <<~XML,
        <workbook #{namespace} xmlns:r="#{relationships}">#{workbook_properties}<sheets><sheet name="S" sheetId="1" r:id="rId1"/></sheets></workbook>
      XML
      "xl/_rels/workbook.xml.rels" => <<~XML,
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="#{relationships}/worksheet" Target="worksheets/sheet1.xml"/>
        </Relationships>
      XML
      "xl/styles.xml" => styles,
      "xl/sharedStrings.xml" => shared,
      "xl/worksheets/sheet1.xml" => "<worksheet #{namespace}><sheetData>#{rows}</sheetData></worksheet>"
    }
    Tempfile.create(["sheet", ".xlsx"], binmode: true) do |file|
      file.write(Zip::OutputStream.write_buffer { |zip| parts.each { |name, body| zip.put_next_entry(name) && zip.write(body) } }.string)
      file.flush
      roo = Roo::Spreadsheet.open(file.path, disable_html_wrapper: true)
      # An empty text and a missing cell are the same value for the parser.
      expected = (1..roo.last_row).map { |number| roo.row(number).map { |value| value == "" ? nil : value } }
      strings = SgWorker::Processing::XlsxSharedStrings.read(Zip::File.open(file.path))
      reader = described_class.new(Roo::Spreadsheet.open(file.path), strings)

      expect((1..reader.last_row).map { |number| reader.row(number) }).to eq(expected)
    end
  end
end
