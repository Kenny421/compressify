# frozen_string_literal: true

require "test_helper"
require "tempfile"

class ImageWatermarkTest < Minitest::Test
  Filename = Struct.new(:base, :extension_without_delimiter)
  Blob = Struct.new(:path, :content_type, :filename) do
    def open(tmpdir: nil)
      File.open(path, "rb") { |file| yield file }
    end
  end

  class ImageContext
    attr_reader :output, :snapshot

    def initialize(options)
      @options = options
    end

    def merged_image_options = @options
    def fingerprint_for(_blob) = "fingerprint"
    def blob_extension(_blob) = "png"
    def extension_for_content_type(_type) = "png"
    def tempfile_dir = nil
    def preserve_image_result(image) = yield(image) || image
    def adaptive_quality_for(base_quality:, image:, blob:) = base_quality
    def symbolize_keys(hash) = hash.symbolize_keys
    def content_type_for(_format) = "image/png"
    def attachment_id_for_log = 1
    def log_error(_message); end

    def attach_output!(outfile:, options_snapshot:, **_other)
      @output = File.binread(outfile.path)
      @snapshot = options_snapshot
    end
  end

  def rgb_image(width = 400, height = 300, color = [80, 80, 80])
    Vips::Image.black(width, height).new_from_image(color).copy(interpretation: :srgb)
  end

  def test_watermark_is_in_encoded_output_and_is_translucent
    original = rgb_image
    Tempfile.create(["source", ".png"]) do |file|
      original.write_to_file(file.path)
      blob = Blob.new(file.path, "image/png", Filename.new("source", "png"))
      options = { format: :png, quality: 80, strip: false, watermark: { text: "KinkVybez", opacity: 0.6 } }
      context = ImageContext.new(options)

      Compressify::ImageProcessor.new(context: context, blob: blob).call

      result = Vips::Image.new_from_buffer(context.output, "")
      assert_equal [400, 300], [result.width, result.height]
      assert_equal [80, 80, 80], result.getpoint(2, 2).first(3).map(&:round)
      changed = (result.extract_band(0).cast(:int) - original.extract_band(0).cast(:int)).abs
      assert_operator changed.max, :>, 0
      assert_operator result.extract_band(0).max, :<, 255
      assert_equal "KinkVybez", context.snapshot[:watermark][:text]
    end
  end

  def test_default_processing_does_not_add_a_watermark
    original = rgb_image
    Tempfile.create(["source", ".png"]) do |file|
      original.write_to_file(file.path)
      blob = Blob.new(file.path, "image/png", Filename.new("source", "png"))
      context = ImageContext.new(format: :png, quality: 80, strip: false)
      Compressify::ImageProcessor.new(context: context, blob: blob).call
      result = Vips::Image.new_from_buffer(context.output, "")
      difference = (result.extract_band(0).cast(:int) - original.extract_band(0).cast(:int)).abs
      assert_equal 0, difference.max
    end
  end

  def test_watermark_supports_small_and_transparent_images
    [rgb_image(1, 1), rgb_image(2, 2), rgb_image(30, 20).bandjoin(128)].each do |image|
      result = Compressify::ImageWatermark.call(image, text: "KinkVybez", position: :center)
      assert_equal [image.width, image.height], [result.width, result.height]
      assert_equal 4, result.bands
      result.write_to_buffer(".png")
    end
  end

  def test_text_is_escaped_before_pango_rendering
    result = Compressify::ImageWatermark.call(rgb_image, text: "<b>& text</b>")
    assert_equal 400, result.width
    result.write_to_buffer(".png")
  end

  def test_invalid_options_fail_without_attaching_an_output
    [{}, { text: "" }, { text: "line\nbreak" }, { text: "x", opacity: 0 },
     { text: "x", opacity: 1.1 }, { text: "x", position: :outside }, "bad"].each do |option|
      assert_raises(ArgumentError) { Compressify::ImageWatermark.validate!(option) }
    end
    Tempfile.create(["source", ".png"]) do |file|
      rgb_image.write_to_file(file.path)
      blob = Blob.new(file.path, "image/png", Filename.new("source", "png"))
      context = ImageContext.new(format: :png, quality: 80, strip: false, watermark: { text: "", opacity: 0.6 })
      assert_raises(ArgumentError) { Compressify::ImageProcessor.new(context: context, blob: blob).call }
      assert_nil context.output
    end
  end

  def test_watermark_options_are_part_of_fingerprint_and_override_skip_rules
    blob = Struct.new(:key, :byte_size, :metadata, :content_type, :filename).new(
      "source-key", 100, { "width" => 50, "height" => 50 }, "image/png", Filename.new("source", "png")
    )
    attachment = Struct.new(:blob).new(blob)
    options = { resize_to_limit: [100, 100], watermark: { text: "KinkVybez", opacity: 0.6 } }
    processor = Compressify::Processor.new(attachment: attachment, options: options)
    processor.instance_variable_set(:@target_name, :image)
    other = Compressify::Processor.new(attachment: attachment, options: options.merge(watermark: { text: "Other" }))
    other.instance_variable_set(:@target_name, :image)

    assert_equal options[:watermark], processor.send(:merged_image_options)[:watermark]
    refute_equal processor.send(:fingerprint_for, blob), other.send(:fingerprint_for, blob)
    assert processor.send(:image_transform_requested?, blob, processor.send(:merged_image_options))
    old_skip = Compressify.config.skip_if_no_resize_needed
    Compressify.config.skip_if_no_resize_needed = true
    refute processor.send(:skip_if_no_resize_needed?, blob, processor.send(:merged_image_options))
    refute processor.send(:tiny_image?, blob, processor.send(:merged_image_options))
  ensure
    Compressify.config.skip_if_no_resize_needed = old_skip
  end
end
