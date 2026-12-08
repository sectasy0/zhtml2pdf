from setuptools import setup

setup(
  name="zhtml2pdf",
  version="0.0.1",
  description="Python bindings for the supervised native zhtml2pdf renderer",
  author="sectasy0",
  author_email="sectasy0@gmail.com",
  url="https://pypi.org/project/zhtml2pdf/",
  license="MIT",
  py_modules=["zhtml2pdf"],
  package_dir={"": "src"},
  include_package_data=True,
  python_requires=">=3.6",
  classifiers=[
    "Programming Language :: Python :: 3",
    "License :: OSI Approved :: MIT License",
    "Operating System :: POSIX :: Linux",
  ],
)
