module ClassMethods
  def find_or_raise(id)
    find(id)
  end

  def model_class2
    model_class
  end
end

user = User.find(1) #: User
model = User.find_or_raise(1) #: Model
