class RBS::Location
  def as_lsp_range
    {
      start: {
          line: start_line - 1,
          character: start_column
      },
      end: {
        line: end_line - 1,
        character: end_column
      }
    }
  end
end
